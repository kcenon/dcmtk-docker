#!/bin/bash
set -euo pipefail

# C-ECHO Connectivity Test
# Tests DICOM verification (C-ECHO) against all SCP services and negative
# connection/host failure handling.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# ── Configuration (from environment or defaults) ──────
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
PACS2_HOST="${PACS2_HOST:-pacs-server-2}"
PACS2_PORT="${PACS2_PORT:-${PACS_PORT}}"
PACS2_AE="${PACS2_AE_TITLE:-DCMTK_PAC2}"
STORESCP_HOST="${STORESCP_HOST:-storescp-receiver}"
STORESCP_PORT="${STORESCP_PORT:-${PACS_PORT}}"
STORESCP_AE="${STORESCP_AE_TITLE:-STORE_SCP}"
WLM_HOST="${WLM_HOST:-mwl-server}"
WLM_PORT="${WLM_PORT:-${PACS_PORT}}"
WLM_AE="${WLM_AE_TITLE:-DCMTK_WLM}"
MY_AE="${AE_TITLE:-TEST_SCU}"
UNUSED_PORT="${UNUSED_PORT:-19999}"

run_expect_conn_fail() {
    local description="$1"
    local expected_regex="$2"
    shift 2
    TEST_TOTAL=$((TEST_TOTAL + 1))

    local rc=0 output
    output=$("$@" 2>&1) || rc=$?
    if [ "${rc}" -ne 0 ] \
       && grep -Eq "${expected_regex}" <<<"${output}" \
       && ! grep -qiE 'Invalid parameter|usage:' <<<"${output}"; then
        print_pass "C-ECHO: ${description}"
        TEST_PASSED=$((TEST_PASSED + 1))
        return 0
    fi
    print_fail "C-ECHO: ${description} (rc=${rc})"
    print_verbose "${output}"
    TEST_FAILED=$((TEST_FAILED + 1))
    return 1
}

# ── Tests ─────────────────────────────────────────────
print_header "C-ECHO Connectivity Tests"

# Test 1: Primary PACS
run_test "pacs-server (${PACS_AE}) connectivity" "C-ECHO" \
    echoscu -aet "${MY_AE}" -aec "${PACS_AE}" "${PACS_HOST}" "${PACS_PORT}" || true

# Test 2: Secondary PACS
run_test "pacs-server-2 (${PACS2_AE}) connectivity" "C-ECHO" \
    echoscu -aet "${MY_AE}" -aec "${PACS2_AE}" "${PACS2_HOST}" "${PACS2_PORT}" || true

# Test 3: Store SCP Receiver
run_test "storescp-receiver (${STORESCP_AE}) connectivity" "C-ECHO" \
    echoscu -aet "${MY_AE}" -aec "${STORESCP_AE}" "${STORESCP_HOST}" "${STORESCP_PORT}" || true

# Test 4: Modality Worklist Server
run_test "mwl-server (${WLM_AE}) connectivity" "C-ECHO" \
    echoscu -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" || true

# Test 5: Unused valid port must fail via TCP connection refusal, not CLI overflow (#141)
run_expect_conn_fail "unused port ${UNUSED_PORT} connection refused" \
    'Connection refused|Association Request Failed|TCP Initialization Error' \
    echoscu -aet "${MY_AE}" -aec "${PACS_AE}" -to 2 "${PACS_HOST}" "${UNUSED_PORT}" || true

# Test 6: Unreachable host must fail via transport/DNS failure
run_expect_conn_fail "unreachable host fails cleanly" \
    'Association Request Failed|TCP Initialization Error|Unknown Host|Failed' \
    echoscu -aet "${MY_AE}" -aec "${PACS_AE}" -to 2 nonexistent-host "${PACS_PORT}" || true

# ── Summary ───────────────────────────────────────────
print_summary "C-ECHO"
[ "${TEST_FAILED}" -eq 0 ]
