#!/bin/bash
set -euo pipefail

# Restricted Mode (AE Title Whitelist) Negative & Reachability Tests
#
# Verifies that when the stack is launched with the restricted compose
# override (docker-compose.restricted.yml), dcmqrscp REJECTS associations
# whose Calling AE Title is not enumerated under the HostTable "all_peers"
# whitelist, while accepting whitelisted callers (TEST_SCU).
# Positive C-STORE/C-FIND/C-MOVE/C-GET under the restricted profile are
# exercised in CI right after this script (#141).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# ── Configuration (from environment or defaults) ──────
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
PACS2_HOST="${PACS2_HOST:-pacs-server-2}"
PACS2_PORT="${PACS2_PORT:-${PACS_PORT}}"
PACS2_AE="${PACS2_AE_TITLE:-DCMTK_PAC2}"
KNOWN_AE="${AE_TITLE:-TEST_SCU}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"

# An AE Title that is intentionally NOT listed in the restricted HostTable.
UNKNOWN_AE="ROGUE_SCU"

run_expect_assoc_rejected() {
    local description="$1"
    local prefix="$2"
    shift 2
    TEST_TOTAL=$((TEST_TOTAL + 1))

    local rc=0 output
    output=$("$@" 2>&1) || rc=$?
    if [ "${rc}" -ne 0 ] \
       && grep -Eqi 'Association Rejected|Calling AE|BadAEService|Rejected' <<<"${output}" \
       && ! grep -Eqi 'Bad DICOM file|No such file|Invalid parameter|usage:' <<<"${output}"; then
        print_pass "${prefix}: ${description}"
        TEST_PASSED=$((TEST_PASSED + 1))
        return 0
    fi

    print_fail "${prefix}: ${description} (expected association rejection, rc=${rc})"
    print_verbose "${output}"
    TEST_FAILED=$((TEST_FAILED + 1))
    return 1
}

# ── Preflight: verify Primary & Secondary PACS are reachable for known AE ──
print_header "Restricted Mode Tests"

if ! ensure_scp_reachable "Primary PACS" "${PACS_HOST}" "${PACS_PORT}" \
        "${PACS_AE}" "${KNOWN_AE}"; then
    print_fail "Primary PACS not reachable; cannot run restricted-mode tests." >&2
    exit 1
fi
if ! ensure_scp_reachable "Secondary PACS" "${PACS2_HOST}" "${PACS2_PORT}" \
        "${PACS2_AE}" "${KNOWN_AE}"; then
    print_fail "Secondary PACS not reachable; cannot run restricted-mode tests." >&2
    exit 1
fi

if [ ! -d "${TEST_DATA_DIR}/ct" ] || [ "$(find "${TEST_DATA_DIR}/ct" -name '*.dcm' 2>/dev/null | wc -l)" -eq 0 ]; then
    /usr/local/bin/generate-test-data.sh "${TEST_DATA_DIR}" >/dev/null
fi
PROBE_DCM=$(find "${TEST_DATA_DIR}/ct" -name '*.dcm' 2>/dev/null | head -1)
if [ -z "${PROBE_DCM}" ] || [ ! -s "${PROBE_DCM}" ]; then
    print_fail "Restricted Mode: no real DICOM fixture available for C-STORE probe" >&2
    exit 1
fi

# ── Negative Tests (association rejection required) ───
run_expect_assoc_rejected "Primary PACS rejects unknown Calling AE (${UNKNOWN_AE})" "C-ECHO" \
    echoscu -aet "${UNKNOWN_AE}" -aec "${PACS_AE}" -to 5 \
        "${PACS_HOST}" "${PACS_PORT}" || true

run_expect_assoc_rejected "Secondary PACS rejects unknown Calling AE (${UNKNOWN_AE})" "C-ECHO" \
    echoscu -aet "${UNKNOWN_AE}" -aec "${PACS2_AE}" -to 5 \
        "${PACS2_HOST}" "${PACS2_PORT}" || true

# Send a real DICOM object so storescu reaches association negotiation rather
# than failing locally on an invalid file (#141).
run_expect_assoc_rejected "Primary PACS rejects unknown Calling AE on C-STORE" "C-STORE" \
    storescu -aet "${UNKNOWN_AE}" -aec "${PACS_AE}" -to 5 \
        "${PACS_HOST}" "${PACS_PORT}" "${PROBE_DCM}" || true

run_expect_assoc_rejected "Primary PACS rejects unknown Calling AE on C-FIND" "C-FIND" \
    findscu -aet "${UNKNOWN_AE}" -aec "${PACS_AE}" -S -to 5 \
        -k QueryRetrieveLevel=STUDY -k PatientName="*" \
        "${PACS_HOST}" "${PACS_PORT}" || true

# ── Positive Sanity (whitelisted caller succeeds) ────
run_test "Primary PACS accepts known Calling AE (${KNOWN_AE})" "C-ECHO" \
    echoscu -aet "${KNOWN_AE}" -aec "${PACS_AE}" -to 5 \
        "${PACS_HOST}" "${PACS_PORT}" || true

run_test "Secondary PACS accepts known Calling AE (${KNOWN_AE})" "C-ECHO" \
    echoscu -aet "${KNOWN_AE}" -aec "${PACS2_AE}" -to 5 \
        "${PACS2_HOST}" "${PACS2_PORT}" || true

# ── Summary ───────────────────────────────────────────
print_summary "Restricted Mode"
[ "${TEST_FAILED}" -eq 0 ]
