#!/usr/bin/env bash
set -euo pipefail

# Independent TLS check: no PACS, shared certificates, or published port needed.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/test-helpers.sh
source "${SCRIPT_DIR}/test-helpers.sh"
# shellcheck source=tests/integrity-helpers.sh
source "${SCRIPT_DIR}/integrity-helpers.sh"

PORT="${TLS_RUNTIME_PORT:-21114}"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || {
    print_fail 'TLS runtime port must be an integer from 1024 to 65535'
    exit 1
}
WORK=$(mktemp -d "${TLS_EVIDENCE_DIR:-/tmp}/tls-runtime-XXXXXX")
SCP_PID=''
cleanup() {
    local rc=$?
    trap - EXIT
    if [ -n "$SCP_PID" ]; then
        kill "$SCP_PID" 2>/dev/null || true
        wait "$SCP_PID" 2>/dev/null || true
    fi
    if [ "$rc" -ne 0 ]; then
        print_fail "TLS runtime failed; evidence retained in ${WORK}"
        tail -n 30 "${WORK}"/*.log 2>/dev/null || true
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
print_header 'Independent DICOM TLS Runtime'
echo "TLS runtime evidence: ${WORK}"
for tool in storescp echoscu storescu; do
    help_text=$("$tool" --help 2>&1 || true)
    [[ "$help_text" == *--enable-tls* ]] || {
        print_fail "${tool} has no TLS support"
        exit 1
    }
done
# Refuse an occupied port; never connect to or terminate an unrelated listener.
if nc -z 127.0.0.1 "$PORT"; then
    print_fail "TLS runtime port ${PORT} is already occupied"
    exit 1
fi
/usr/local/bin/gen-certs.sh "${WORK}/certs" > "${WORK}/certs.log" 2>&1
CERT="${WORK}/certs"
if [ -e "${CERT}/ca-key.pem" ]; then
    print_fail "TLS runtime: ephemeral CA key persisted at ${CERT}/ca-key.pem"
    exit 1
fi
mkdir "${WORK}/received"
storescp -v +tls "${CERT}/server-key.pem" "${CERT}/server-cert.pem" \
    +cf "${CERT}/ca-cert.pem" -rc -aet TLS_RUNTIME_SCP \
    -od "${WORK}/received" --filename-extension .dcm "$PORT" \
    > "${WORK}/server.log" 2>&1 &
SCP_PID=$!
TLS_ARGS=(+tls "${CERT}/client-key.pem" "${CERT}/client-cert.pem"
    +cf "${CERT}/ca-cert.pem" -rc -aet TLS_RUNTIME_SCU -aec TLS_RUNTIME_SCP)
ready=false
for attempt in {1..10}; do
    kill -0 "$SCP_PID" 2>/dev/null || break
    if timeout 5 echoscu -to 2 "${TLS_ARGS[@]}" 127.0.0.1 "$PORT" \
            > "${WORK}/echo.log" 2>&1; then
        ready=true
        break
    fi
    echo "Waiting for TLS listener (attempt ${attempt})"
    sleep 0.2
done
[ "$ready" = true ] && kill -0 "$SCP_PID" 2>/dev/null || exit 1
TEST_TOTAL=1; TEST_PASSED=1
print_pass 'TLS runtime: authenticated C-ECHO succeeds'

# Generate private fixtures so this check is independent of PACS/test-all state.
GENERATE_PIXEL_DATA=true /usr/local/bin/generate-test-data.sh "${WORK}/input" \
    > "${WORK}/generate.log" 2>&1
mkdir "${WORK}/source"
source_files=("${WORK}/input/ct/"*.dcm)
cp "${source_files[0]}" "${WORK}/source/object.dcm"
dicom_manifest "${WORK}/expected.tsv" "${WORK}/source"
timeout 30 storescu -v -to 5 "${TLS_ARGS[@]}" 127.0.0.1 "$PORT" \
    "${WORK}/source/object.dcm" > "${WORK}/store.log" 2>&1
grep -Eq 'Store Response.*Success' "${WORK}/store.log"
dicom_manifest "${WORK}/actual.tsv" "${WORK}/received"
diff -u "${WORK}/expected.tsv" "${WORK}/actual.tsv"
TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_PASSED=$((TEST_PASSED + 1))
print_pass 'TLS runtime: C-STORE preserves UID, metadata and complete PixelData'

plain_rc=0
timeout 10 echoscu -to 3 -aet TLS_RUNTIME_SCU -aec TLS_RUNTIME_SCP \
    127.0.0.1 "$PORT" > "${WORK}/plaintext.log" 2>&1 || plain_rc=$?
plain_out=$(cat "${WORK}/plaintext.log" 2>/dev/null || true)
if [ "$plain_rc" -eq 0 ] || [ "$plain_rc" -eq 124 ] || [ "$plain_rc" -eq 137 ] \
   || ! grep -Eqi 'Association Request Failed|TCP Initialization Error|Peer aborted|Connection reset|EOF|closed|Protocol Error|TLS|SSL|handshake' <<<"${plain_out}" \
   || grep -Eqi 'Invalid parameter|usage:|No such file|Unknown option' <<<"${plain_out}"; then
    cat "${WORK}/plaintext.log" 2>/dev/null || true
    print_fail "TLS runtime: plaintext rejection assertion failed (rc=${plain_rc})"
    exit 1
fi
mkdir -p "${WORK}/rogue"
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${WORK}/rogue/key.pem" -out "${WORK}/rogue/cert.pem" \
    -days 1 -subj "/CN=rogue-runtime-scu" 2>/dev/null
rogue_rc=0
timeout 10 echoscu -to 3 \
    +tls "${WORK}/rogue/key.pem" "${WORK}/rogue/cert.pem" \
    +cf "${CERT}/ca-cert.pem" -rc \
    -aet TLS_RUNTIME_SCU -aec TLS_RUNTIME_SCP \
    127.0.0.1 "$PORT" > "${WORK}/rogue.log" 2>&1 || rogue_rc=$?
rogue_out=$(cat "${WORK}/rogue.log" 2>/dev/null || true)
if [ "$rogue_rc" -eq 0 ] || [ "$rogue_rc" -eq 124 ] || [ "$rogue_rc" -eq 137 ] \
   || ! grep -Eqi 'TLS|SSL|certificate|alert|handshake|Association Request Failed|Peer aborted|Connection reset|EOF|closed' <<<"${rogue_out}" \
   || grep -Eqi 'Invalid parameter|usage:|No such file|Unknown option' <<<"${rogue_out}"; then
    cat "${WORK}/rogue.log" 2>/dev/null || true
    print_fail "TLS runtime: untrusted cert rejection assertion failed (rc=${rogue_rc})"
    exit 1
fi
# The negative result counts only while our listener remains alive and healthy.
kill -0 "$SCP_PID"
timeout 10 echoscu -to 3 "${TLS_ARGS[@]}" 127.0.0.1 "$PORT" \
    > "${WORK}/after-plaintext.log" 2>&1
TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_PASSED=$((TEST_PASSED + 1))
print_pass 'TLS runtime: plaintext and untrusted certs are refused and the TLS listener remains healthy'

# Test 4: gen-certs.sh lifecycle: ephemeral CA key, split-dir isolation,
# idempotency, legacy ca-key purge, and SAN-drift regeneration.
lc_dir="${WORK}/cert-lifecycle"
mkdir -p "${lc_dir}/srv" "${lc_dir}/cli"
/usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run1.log" 2>&1
test ! -e "${lc_dir}/srv/ca-key.pem"
test ! -e "${lc_dir}/cli/ca-key.pem"
test ! -e "${lc_dir}/cli/server-key.pem"
test ! -e "${lc_dir}/cli/server-cert.pem"
test "$(stat -c '%a' "${lc_dir}/srv/server-key.pem")" = "600"
test "$(stat -c '%a' "${lc_dir}/srv/server-cert.pem")" = "644"
test "$(stat -c '%a' "${lc_dir}/srv/ca-cert.pem")" = "644"
test "$(stat -c '%a' "${lc_dir}/srv/.san.sig")" = "644"
test "$(stat -c '%a' "${lc_dir}/cli/client-key.pem")" = "640"
test "$(stat -c '%a' "${lc_dir}/cli/client-cert.pem")" = "644"
test "$(stat -c '%a' "${lc_dir}/cli/ca-cert.pem")" = "644"
test -z "$(find "${lc_dir}/srv" "${lc_dir}/cli" -name '*.tmp.*' 2>/dev/null || true)"
openssl verify -CAfile "${lc_dir}/srv/ca-cert.pem" -purpose sslserver "${lc_dir}/srv/server-cert.pem" >/dev/null
openssl verify -CAfile "${lc_dir}/cli/ca-cert.pem" -purpose sslclient "${lc_dir}/cli/client-cert.pem" >/dev/null
serial1=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -serial)

/usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run2.log" 2>&1
grep -q 'skipping\.' "${lc_dir}/run2.log"
serial2=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -serial)
[ "${serial1}" = "${serial2}" ]

# Legacy ca-key.pem must force regeneration and remove the key.
printf 'LEGACY_KEY\n' > "${lc_dir}/srv/ca-key.pem"
/usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run3.log" 2>&1
grep -q 'generating X.509 v3' "${lc_dir}/run3.log"
test ! -e "${lc_dir}/srv/ca-key.pem"

# Changing TLS_SERVER_SAN must regenerate certificates with updated SAN.
TLS_SERVER_SAN="DNS:custom-pacs,DNS:localhost,IP:127.0.0.1" \
    /usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run4.log" 2>&1
san_out=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -ext subjectAltName)
grep -q 'DNS:custom-pacs' <<<"${san_out}"
test ! -e "${lc_dir}/srv/ca-key.pem"

# IP-only TLS_SERVER_SAN must generate cleanly and remain idempotent on re-run.
TLS_SERVER_SAN="IP:127.0.0.1" \
    /usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run5.log" 2>&1
ip_san_out=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -ext subjectAltName)
grep -q 'IP Address:127\.0\.0\.1' <<<"${ip_san_out}"
test ! -e "${lc_dir}/srv/ca-key.pem"
ip_serial1=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -serial)

TLS_SERVER_SAN="IP:127.0.0.1" \
    /usr/local/bin/gen-certs.sh "${lc_dir}/srv" "${lc_dir}/cli" >"${lc_dir}/run6.log" 2>&1
grep -q 'skipping\.' "${lc_dir}/run6.log"
ip_serial2=$(openssl x509 -in "${lc_dir}/srv/server-cert.pem" -noout -serial)
[ "${ip_serial1}" = "${ip_serial2}" ]
TEST_TOTAL=$((TEST_TOTAL + 1)); TEST_PASSED=$((TEST_PASSED + 1))
print_pass 'TLS runtime: ephemeral CA key, split-dir isolation, and SAN-drift regeneration verified'
print_summary 'TLS Runtime'
