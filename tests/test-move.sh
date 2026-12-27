#!/bin/bash
set -euo pipefail

# C-MOVE Retrieval Test
# Tests retrieving images from PACS to the storescp-receiver destination.
#
# C-MOVE flow:
#   test-client (SCU) --C-MOVE request--> pacs-server (SCP)
#                                            |
#                                            +--C-STORE--> storescp-receiver (destination)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# ── Configuration ─────────────────────────────────────
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
MY_AE="${AE_TITLE:-TEST_SCU}"
STORESCP_HOST="${STORESCP_HOST:-storescp-receiver}"
STORESCP_PORT="${STORESCP_PORT:-${PACS_PORT}}"
STORESCP_AE="${STORESCP_AE_TITLE:-STORE_SCP}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"
OID_ROOT="${OID_ROOT:-${DEFAULT_OID_ROOT}}"
RECEIVER_STORAGE_DIR="$(receiver_storage_dir)"
# Bounded poll timeout for storescp to flush incoming instances to disk before
# counting them. Avoids blind sleeps while failing fast on missing files.
MOVE_SETTLE_TIMEOUT="${MOVE_SETTLE_TIMEOUT:-10}"
print_verbose "OID_ROOT=${OID_ROOT}"
print_verbose "RECEIVER_STORAGE_DIR=${RECEIVER_STORAGE_DIR}"

# ── Preamble: verify required SCPs are reachable ──────
# Both the source PACS and the storescp-receiver destination must be up
# before any C-MOVE work. Fail fast with a clear message if either is
# missing, so this script can be invoked standalone in any order.
ensure_scp_reachable "source PACS"        "${PACS_HOST}"     "${PACS_PORT}"     "${PACS_AE}"     "${MY_AE}" || exit 1
ensure_scp_reachable "storescp-receiver"  "${STORESCP_HOST}" "${STORESCP_PORT}" "${STORESCP_AE}" "${MY_AE}" || exit 1

# ── Ensure PACS has data ──────────────────────────────
ensure_pacs_data "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" "${MY_AE}" "${TEST_DATA_DIR}"

print_header "C-MOVE Retrieval Tests"

# ── Prerequisite: storescp-receiver reachable ─────────
TEST_TOTAL=$((TEST_TOTAL + 1))
if echoscu -aet "${MY_AE}" -aec "${STORESCP_AE}" "${STORESCP_HOST}" "${STORESCP_PORT}" >/dev/null 2>&1; then
    print_pass "C-MOVE: prerequisite - storescp-receiver is reachable"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-MOVE: prerequisite - storescp-receiver is NOT reachable"
    echo "       C-MOVE tests require storescp-receiver to be running."
    TEST_FAILED=$((TEST_FAILED + 1))
    print_summary "C-MOVE"
    exit 1
fi

# ── Receiver storage cleanup (precondition) ───────────
# Wipe any instances left behind by a previous suite run so the per-case
# count and UID checks below reflect what THIS test actually retrieved.
# See issue #33.
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}" || exit 1

# ── Test 1: C-MOVE CT study (PAT001, 5 instances) ────
CT_STUDY_UID="${MANIFEST_CT_STUDY_UID}"
CT_EXPECTED="${MANIFEST_CT_COUNT}"
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
run_test "retrieve CT study PAT001 to ${STORESCP_AE}" "C-MOVE" \
    movescu -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID="${CT_STUDY_UID}" || true
wait_for_receiver_count "${CT_EXPECTED}" "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "CT study PAT001 instance count" "${CT_EXPECTED}" "${RECEIVER_STORAGE_DIR}" || true
verify_move_uids  "CT study PAT001 UIDs"           "${CT_STUDY_UID}" "" "${RECEIVER_STORAGE_DIR}" || true

# ── Test 2: C-MOVE MR study (PAT002, 6 instances) ────
MR_STUDY_UID="${MANIFEST_MR_STUDY_UID}"
MR_EXPECTED="${MANIFEST_MR_COUNT}"
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
run_test "retrieve MR study PAT002 to ${STORESCP_AE}" "C-MOVE" \
    movescu -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID="${MR_STUDY_UID}" || true
wait_for_receiver_count "${MR_EXPECTED}" "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "MR study PAT002 instance count" "${MR_EXPECTED}" "${RECEIVER_STORAGE_DIR}" || true
verify_move_uids  "MR study PAT002 UIDs"           "${MR_STUDY_UID}" "" "${RECEIVER_STORAGE_DIR}" || true

# ── Test 3: C-MOVE CR study (PAT003, 2 instances) ────
CR_STUDY_UID="${MANIFEST_CR_STUDY_UID}"
CR_EXPECTED="${MANIFEST_CR_COUNT}"
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
run_test "retrieve CR study PAT003 to ${STORESCP_AE}" "C-MOVE" \
    movescu -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID="${CR_STUDY_UID}" || true
wait_for_receiver_count "${CR_EXPECTED}" "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "CR study PAT003 instance count" "${CR_EXPECTED}" "${RECEIVER_STORAGE_DIR}" || true
verify_move_uids  "CR study PAT003 UIDs"           "${CR_STUDY_UID}" "" "${RECEIVER_STORAGE_DIR}" || true

# ── Test 4: C-MOVE nonexistent study (graceful) ──────
# Nonexistent retrievals must not leave anything on the receiver. Clean
# first so the count check below isolates this case.
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
TEST_TOTAL=$((TEST_TOTAL + 1))
MOVE_RC=0
MOVE_OUTPUT=$(movescu -v -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
    -S "${PACS_HOST}" "${PACS_PORT}" \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="${MANIFEST_NONEXISTENT_STUDY_UID}" 2>&1) || MOVE_RC=$?

if [ "${MOVE_RC}" -eq 0 ] \
   && grep -qE "Final Move Response|Move Response:.*\(Success\)" <<<"${MOVE_OUTPUT}" \
   && ! grep -qiE "error|refused|abort|rejected" <<<"${MOVE_OUTPUT}"; then
    print_pass "C-MOVE: nonexistent study handled gracefully"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-MOVE: nonexistent study (unexpected status rc=${MOVE_RC})"
    printf '%s\n' "${MOVE_OUTPUT}" | tail -n 10
    TEST_FAILED=$((TEST_FAILED + 1))
fi
wait_for_receiver_count 0 "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "nonexistent study leaves receiver empty" 0 "${RECEIVER_STORAGE_DIR}" || true

# ── Test 5: C-MOVE at SERIES level ───────────────────
# Retrieve only the T1 series from PAT002's MR study (3 instances).
T1_SERIES_UID="${MANIFEST_MR_T1_SERIES_UID}"
T1_EXPECTED="${MANIFEST_MR_T1_COUNT}"
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
run_test "retrieve MR T1 series (SERIES level) to ${STORESCP_AE}" "C-MOVE" \
    movescu -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=SERIES \
        -k StudyInstanceUID="${MR_STUDY_UID}" \
        -k SeriesInstanceUID="${T1_SERIES_UID}" || true
wait_for_receiver_count "${T1_EXPECTED}" "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "MR T1 series instance count"  "${T1_EXPECTED}"     "${RECEIVER_STORAGE_DIR}" || true
verify_move_uids  "MR T1 series UIDs"            "${MR_STUDY_UID}"    "${T1_SERIES_UID}" "${RECEIVER_STORAGE_DIR}" || true

# ── Test 6: C-MOVE at IMAGE level ────────────────────
CT_INST1_UID="${MANIFEST_CT_SERIES_UID}.1"
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
run_test "retrieve single CT instance (IMAGE level) to ${STORESCP_AE}" "C-MOVE" \
    movescu -aet "${MY_AE}" -aec "${PACS_AE}" -aem "${STORESCP_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=IMAGE \
        -k StudyInstanceUID="${CT_STUDY_UID}" \
        -k SeriesInstanceUID="${MANIFEST_CT_SERIES_UID}" \
        -k SOPInstanceUID="${CT_INST1_UID}" || true
wait_for_receiver_count 1 "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "CT IMAGE-level instance count" 1 "${RECEIVER_STORAGE_DIR}" || true
verify_move_uids  "CT IMAGE-level UIDs" "${CT_STUDY_UID}" "${MANIFEST_CT_SERIES_UID}" "${RECEIVER_STORAGE_DIR}" || true
TEST_TOTAL=$((TEST_TOTAL + 1))
RECV_INST1=$(find "${RECEIVER_STORAGE_DIR}" -type f -name '*.dcm' -print -quit 2>/dev/null || true)
GOT_INST1_SOP=""
if [ -n "${RECV_INST1}" ]; then
    GOT_INST1_SOP=$(dcmdump -Un +P 0008,0018 "${RECV_INST1}" 2>/dev/null \
        | sed -nE 's/.*\[([0-9.]+)\].*/\1/p' | head -1)
fi
if [ "${GOT_INST1_SOP}" = "${CT_INST1_UID}" ]; then
    print_pass "C-MOVE: CT IMAGE-level SOPInstanceUID matches ${CT_INST1_UID}"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-MOVE: CT IMAGE-level SOPInstanceUID expected ${CT_INST1_UID}, got ${GOT_INST1_SOP:-<empty>}"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# ── Test 7: C-MOVE rejects unknown Move Destination AE ─
receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}"
TEST_TOTAL=$((TEST_TOTAL + 1))
UNK_RC=0
UNK_OUTPUT=$(movescu -v -aet "${MY_AE}" -aec "${PACS_AE}" -aem "UNKNOWN_DEST_AE" \
    -S "${PACS_HOST}" "${PACS_PORT}" \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="${CT_STUDY_UID}" 2>&1 | tr -d '\0') || UNK_RC=$?
if grep -qiE 'MoveDestinationUnknown|Move Destination Unknown|0xa801|Refused' <<<"${UNK_OUTPUT}" \
   && ! grep -Eq '(Final Move Response|Move Response:).*\(Success\)' <<<"${UNK_OUTPUT}"; then
    print_pass "C-MOVE: unknown Move Destination AE rejected cleanly (rc=${UNK_RC})"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-MOVE: unknown Move Destination AE did not return expected rejection (rc=${UNK_RC})"
    printf '%s\n' "${UNK_OUTPUT}" | tail -n 10
    TEST_FAILED=$((TEST_FAILED + 1))
fi
wait_for_receiver_count 0 "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
verify_move_count "unknown destination leaves receiver empty" 0 "${RECEIVER_STORAGE_DIR}" || true

# ── Test 8: Receiver health after transfers ───────────
TEST_TOTAL=$((TEST_TOTAL + 1))
if echoscu -aet "${MY_AE}" -aec "${STORESCP_AE}" "${STORESCP_HOST}" "${STORESCP_PORT}" >/dev/null 2>&1; then
    print_pass "C-MOVE: storescp-receiver still healthy after transfers"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-MOVE: storescp-receiver unhealthy after transfers"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# ── Summary ───────────────────────────────────────────
print_summary "C-MOVE"
[ "${TEST_FAILED}" -eq 0 ]
