#!/bin/bash
set -euo pipefail

# TLS Secure Transport Test
# Verifies that, under the TLS overlay:
#   1. Client volume contains only client material + ca-cert.pem (no CA/server keys)
#   2. X.509 v3 SAN, BasicConstraints, and Server/Client EKU are present and valid
#   3. Primary PACS accepts mTLS (+tls -rc) C-ECHO
#   4. Primary PACS refuses plaintext C-ECHO
#   5. Primary PACS refuses untrusted rogue-CA client certificate (mTLS -rc)
#   6. Primary PACS accepts mTLS C-STORE
#   7. Primary PACS accepts mTLS C-FIND
#   8. Primary PACS retrieves exact SOP UIDs, metadata, and PixelData via mTLS C-GET
#   9. Secondary PACS accepts mTLS C-ECHO and refuses plaintext + rogue-CA cert
#  10. Store SCP receiver accepts mTLS C-ECHO/C-STORE (exact manifest) and refuses plaintext + rogue-CA cert
#
# When TLS is not enabled (the default cleartext stack) the suite skips cleanly.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/test-helpers.sh
source "${SCRIPT_DIR}/test-helpers.sh"
# shellcheck source=tests/integrity-helpers.sh
source "${SCRIPT_DIR}/integrity-helpers.sh"

PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
PACS2_HOST="${PACS2_HOST:-pacs-server-2}"
PACS2_PORT="${PACS2_PORT:-${PACS_PORT}}"
PACS2_AE="${PACS2_AE_TITLE:-DCMTK_PAC2}"
STORESCP_HOST="${STORESCP_HOST:-storescp-receiver}"
STORESCP_PORT="${STORESCP_PORT:-${PACS_PORT}}"
STORESCP_AE="${STORESCP_AE_TITLE:-STORE_SCP}"
MY_AE="${AE_TITLE:-TEST_SCU}"
CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"

print_header "TLS Secure Transport Tests"

# Skip cleanly when not running under the TLS overlay.
if [ "${TLS_ENABLED:-false}" != "true" ]; then
    print_skip "TLS not enabled - run with the docker-compose.tls.yml overlay"
    print_summary "TLS"
    exit 0
fi

# Requested TLS must fail when tooling/certificates are missing, not skip.
for tool in echoscu storescu findscu getscu; do
    tool_help=$("$tool" --help 2>&1 || true)
    if [[ "$tool_help" != *--enable-tls* ]] || [[ "$tool_help" != *--require-peer-cert* ]]; then
        print_fail "${tool} lacks --enable-tls or --require-peer-cert"
        exit 1
    fi
done
for cert in client-key.pem client-cert.pem ca-cert.pem; do
    if [ ! -s "${CERT_DIR}/${cert}" ]; then
        print_fail "Missing TLS material: ${CERT_DIR}/${cert}"
        exit 1
    fi
done
if [ ! -d "${TEST_DATA_DIR}/ct" ] || [ "$(find "${TEST_DATA_DIR}/ct" -name '*.dcm' 2>/dev/null | wc -l)" -eq 0 ]; then
    /usr/local/bin/generate-test-data.sh "${TEST_DATA_DIR}"
fi

rm -rf /tmp/tls-overlay-* 2>/dev/null || true
TLS_LOG_DIR=$(mktemp -d /tmp/tls-overlay-XXXXXX)
echo "TLS evidence: ${TLS_LOG_DIR}"
TLS_BASE=(+tls "${CERT_DIR}/client-key.pem" "${CERT_DIR}/client-cert.pem"
    +cf "${CERT_DIR}/ca-cert.pem" -rc -aet "${MY_AE}")
TLS_ARGS=("${TLS_BASE[@]}" -aec "${PACS_AE}")

mkdir -p "${TLS_LOG_DIR}/rogue"
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TLS_LOG_DIR}/rogue/key.pem" -out "${TLS_LOG_DIR}/rogue/cert.pem" \
    -days 1 -subj "/CN=rogue-scu" 2>/dev/null

probe_mtls_echo() {
    local host="$1" port="$2" ae="$3" tag="$4"
    timeout 20 echoscu -to 5 "${TLS_BASE[@]}" -aec "${ae}" "${host}" "${port}" \
        >"${TLS_LOG_DIR}/${tag}-secure.log" 2>&1
}

probe_plaintext_refused() {
    local host="$1" port="$2" ae="$3" tag="$4" rc=0 out=""
    local log="${TLS_LOG_DIR}/${tag}-plaintext.log"
    if timeout 15 echoscu -aet "${MY_AE}" -aec "${ae}" -to 5 "${host}" "${port}" \
            >"${log}" 2>&1; then
        return 1
    else
        rc=$?
        out=$(cat "${log}" 2>/dev/null || true)
        [ "$rc" -ne 124 ] && [ "$rc" -ne 137 ] \
            && grep -Eqi 'Association Request Failed|TCP Initialization Error|Peer aborted|Connection reset|EOF|closed|Protocol Error|TLS|SSL|handshake' <<<"${out}" \
            && ! grep -Eqi 'Invalid parameter|usage:|No such file|Unknown option' <<<"${out}"
    fi
}

probe_rogue_cert_refused() {
    local host="$1" port="$2" ae="$3" tag="$4" rc=0 out=""
    local log="${TLS_LOG_DIR}/${tag}-rogue.log"
    if timeout 15 echoscu -to 5 \
            +tls "${TLS_LOG_DIR}/rogue/key.pem" "${TLS_LOG_DIR}/rogue/cert.pem" \
            +cf "${CERT_DIR}/ca-cert.pem" -rc \
            -aet "${MY_AE}" -aec "${ae}" "${host}" "${port}" \
            >"${log}" 2>&1; then
        return 1
    else
        rc=$?
        out=$(cat "${log}" 2>/dev/null || true)
        [ "$rc" -ne 124 ] && [ "$rc" -ne 137 ] \
            && grep -Eqi 'TLS|SSL|certificate|alert|handshake|Association Request Failed|Peer aborted|Connection reset|EOF|closed' <<<"${out}" \
            && ! grep -Eqi 'Invalid parameter|usage:|No such file|Unknown option' <<<"${out}"
    fi
}

# Test 1: Key separation — client container must never receive CA or server private keys.
TEST_TOTAL=$((TEST_TOTAL + 1))
if [ ! -e "${CERT_DIR}/ca-key.pem" ] && [ ! -e "${CERT_DIR}/server-key.pem" ] && [ ! -e "${CERT_DIR}/server-cert.pem" ]; then
    print_pass "TLS: client volume isolates private CA/server keys"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "TLS: private CA or server material leaked into ${CERT_DIR}"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 2: X.509 v3 SAN, hostname verification, and EKU across all 3 TLS SCPs.
TEST_TOTAL=$((TEST_TOTAL + 1))
client_text=$(openssl x509 -in "${CERT_DIR}/client-cert.pem" -noout -text 2>&1 || true)
san_hosts_ok=true
for target in "${PACS_HOST}:${PACS_PORT}" "${PACS2_HOST}:${PACS2_PORT}" "${STORESCP_HOST}:${STORESCP_PORT}"; do
    t_host="${target%%:*}"
    t_port="${target#*:}"
    t_log="${TLS_LOG_DIR}/s_client-${t_host}.log"
    t_rc=0
    timeout 15 openssl s_client -connect "${t_host}:${t_port}" \
        -servername "${t_host}" -verify_hostname "${t_host}" \
        -CAfile "${CERT_DIR}/ca-cert.pem" \
        -cert "${CERT_DIR}/client-cert.pem" \
        -key "${CERT_DIR}/client-key.pem" \
        -verify_return_error </dev/null >"${t_log}" 2>&1 || t_rc=$?
    if [ "${t_rc}" -ne 0 ]; then
        cat "${t_log}"
        san_hosts_ok=false
    fi
done
sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p' \
    "${TLS_LOG_DIR}/s_client-${PACS_HOST}.log" > "${TLS_LOG_DIR}/live-server-cert.pem"
server_text=$(openssl x509 -in "${TLS_LOG_DIR}/live-server-cert.pem" -noout -text 2>&1 || true)
if [ "${san_hosts_ok}" = true ] \
   && grep -q 'CA:FALSE' <<<"${client_text}" \
   && grep -q 'TLS Web Client Authentication' <<<"${client_text}" \
   && grep -q 'CA:FALSE' <<<"${server_text}" \
   && grep -q 'TLS Web Server Authentication' <<<"${server_text}" \
   && grep -q 'DNS:pacs-server' <<<"${server_text}" \
   && grep -q 'DNS:pacs-server-2' <<<"${server_text}" \
   && grep -q 'DNS:storescp-receiver' <<<"${server_text}" \
   && grep -q 'DNS:localhost' <<<"${server_text}" \
   && grep -q 'IP Address:127.0.0.1' <<<"${server_text}"; then
    print_pass "TLS: X.509 v3 SAN, per-service hostname verification, BasicConstraints, and Server/Client EKU verified"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "TLS: X.509 v3 SAN/hostname/EKU verification failed across TLS SCPs"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 3: Authenticated mTLS C-ECHO succeeds.
TEST_TOTAL=$((TEST_TOTAL + 1))
if probe_mtls_echo "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" "pacs1"; then
    print_pass "TLS: C-ECHO over +tls -rc succeeds with client certificate"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}/pacs1-secure.log"
    print_fail "TLS: C-ECHO over +tls -rc failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 4: Plaintext C-ECHO is refused by the TLS-only PACS.
TEST_TOTAL=$((TEST_TOTAL + 1))
if probe_plaintext_refused "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" "pacs1"; then
    print_pass "TLS: plaintext C-ECHO is correctly refused"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}/pacs1-plaintext.log"
    print_fail "TLS: plaintext C-ECHO was accepted or timed out"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 5: Untrusted rogue-CA client certificate is refused under mTLS (-rc).
TEST_TOTAL=$((TEST_TOTAL + 1))
if probe_rogue_cert_refused "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" "pacs1"; then
    print_pass "TLS: untrusted rogue client certificate is refused under mTLS"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}/pacs1-rogue.log"
    print_fail "TLS: untrusted client certificate was accepted or timed out"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 6: Authenticated mTLS C-STORE succeeds.
TEST_TOTAL=$((TEST_TOTAL + 1))
if timeout 30 storescu -v -to 5 "${TLS_ARGS[@]}" +sd +r "${PACS_HOST}" "${PACS_PORT}" \
        "${TEST_DATA_DIR}/ct/" >"${TLS_LOG_DIR}/store.log" 2>&1 \
   && grep -Eq 'Store Response.*Success' "${TLS_LOG_DIR}/store.log"; then
    print_pass "TLS: C-STORE over +tls -rc succeeds for CT study"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}/store.log"
    print_fail "TLS: C-STORE over +tls -rc failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 7: Authenticated mTLS C-FIND returns the CT study.
TEST_TOTAL=$((TEST_TOTAL + 1))
find_rc=0
find_out=$(timeout 20 findscu -v -S -to 5 "${TLS_ARGS[@]}" "${PACS_HOST}" "${PACS_PORT}" \
    -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${MANIFEST_CT_STUDY_UID}" -k PatientName \
    2>&1 | tr -d '\0') || find_rc=$?
printf '%s\n' "${find_out}" >"${TLS_LOG_DIR}/find.log"
find_count=$(count_find_responses "${find_out}")
if [ "$find_rc" -eq 0 ] && [ "$find_count" -eq 1 ] \
   && grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${find_out}"; then
    print_pass "TLS: C-FIND over +tls -rc returned CT study"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}/find.log"
    print_fail "TLS: C-FIND over +tls -rc failed (rc=${find_rc}, count=${find_count})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 8: Authenticated mTLS C-GET retrieves exact SOP UIDs, metadata, and PixelData.
TEST_TOTAL=$((TEST_TOTAL + 1))
mkdir -p "${TLS_LOG_DIR}/c-get"
dicom_manifest "${TLS_LOG_DIR}/expected.tsv" "${TEST_DATA_DIR}/ct"
if timeout 60 getscu -v -S -to 5 -ta 10 -td 20 "${TLS_ARGS[@]}" \
        -od "${TLS_LOG_DIR}/c-get" "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${MANIFEST_CT_STUDY_UID}" \
        >"${TLS_LOG_DIR}/get.log" 2>&1 \
   && grep -Eq 'Received C-GET Response \(Success\)' "${TLS_LOG_DIR}/get.log"; then
    while IFS= read -r -d '' f; do
        mv "$f" "${f}.dcm"
    done < <(find "${TLS_LOG_DIR}/c-get" -type f ! -name '*.dcm' -print0)
    dicom_manifest "${TLS_LOG_DIR}/actual.tsv" "${TLS_LOG_DIR}/c-get"
    if [ "$(wc -l < "${TLS_LOG_DIR}/actual.tsv")" -eq "${MANIFEST_CT_COUNT}" ] \
       && diff -u "${TLS_LOG_DIR}/expected.tsv" "${TLS_LOG_DIR}/actual.tsv"; then
        print_pass "TLS: C-GET over +tls -rc preserves exact UIDs, metadata, and PixelData"
        TEST_PASSED=$((TEST_PASSED + 1))
    else
        print_fail "TLS: C-GET retrieved content mismatch"
        TEST_FAILED=$((TEST_FAILED + 1))
    fi
else
    cat "${TLS_LOG_DIR}/get.log"
    print_fail "TLS: C-GET over +tls -rc failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 9: Secondary PACS accepts mTLS C-ECHO and refuses plaintext + rogue-CA cert.
TEST_TOTAL=$((TEST_TOTAL + 1))
if probe_mtls_echo "${PACS2_HOST}" "${PACS2_PORT}" "${PACS2_AE}" "pacs2" \
   && probe_plaintext_refused "${PACS2_HOST}" "${PACS2_PORT}" "${PACS2_AE}" "pacs2" \
   && probe_rogue_cert_refused "${PACS2_HOST}" "${PACS2_PORT}" "${PACS2_AE}" "pacs2"; then
    print_pass "TLS: pacs-server-2 enforces mTLS (accepts client cert, rejects plaintext & rogue CA)"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    cat "${TLS_LOG_DIR}"/pacs2-*.log 2>/dev/null || true
    print_fail "TLS: pacs-server-2 mTLS verification failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 10: Store SCP receiver accepts mTLS C-ECHO/C-STORE and refuses plaintext + rogue-CA cert.
TEST_TOTAL=$((TEST_TOTAL + 1))
first_ct=$(find "${TEST_DATA_DIR}/ct" -maxdepth 1 -name '*.dcm' | sort | head -n 1)
receiver_dir="$(receiver_storage_dir)"
receiver_cleanup_storage "${receiver_dir}"
dicom_manifest "${TLS_LOG_DIR}/rcvr-expected.tsv" "${first_ct}"
if probe_mtls_echo "${STORESCP_HOST}" "${STORESCP_PORT}" "${STORESCP_AE}" "rcvr" \
   && probe_plaintext_refused "${STORESCP_HOST}" "${STORESCP_PORT}" "${STORESCP_AE}" "rcvr" \
   && probe_rogue_cert_refused "${STORESCP_HOST}" "${STORESCP_PORT}" "${STORESCP_AE}" "rcvr" \
   && timeout 30 storescu -v -to 5 "${TLS_BASE[@]}" -aec "${STORESCP_AE}" \
        "${STORESCP_HOST}" "${STORESCP_PORT}" "${first_ct}" >"${TLS_LOG_DIR}/rcvr-store.log" 2>&1 \
   && grep -Eq 'Store Response.*Success' "${TLS_LOG_DIR}/rcvr-store.log"; then
    dicom_manifest "${TLS_LOG_DIR}/rcvr-actual.tsv" "${receiver_dir}"
    if diff -u "${TLS_LOG_DIR}/rcvr-expected.tsv" "${TLS_LOG_DIR}/rcvr-actual.tsv"; then
        print_pass "TLS: storescp-receiver enforces mTLS C-ECHO/C-STORE and rejects plaintext & rogue CA"
        TEST_PASSED=$((TEST_PASSED + 1))
    else
        print_fail "TLS: storescp-receiver stored manifest mismatch"
        TEST_FAILED=$((TEST_FAILED + 1))
    fi
else
    cat "${TLS_LOG_DIR}"/rcvr-*.log 2>/dev/null || true
    print_fail "TLS: storescp-receiver mTLS verification failed"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

print_summary "TLS"
[ "${TEST_FAILED}" -eq 0 ]
