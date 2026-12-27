#!/bin/bash
set -euo pipefail

# C-STORE Test
# Tests storing DICOM files to primary and secondary PACS servers and verifies
# exact study and instance counts via C-FIND.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# ── Configuration ─────────────────────────────────────
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
PACS2_HOST="${PACS2_HOST:-pacs-server-2}"
PACS2_PORT="${PACS2_PORT:-${PACS_PORT}}"
PACS2_AE="${PACS2_AE_TITLE:-DCMTK_PAC2}"
MY_AE="${AE_TITLE:-TEST_SCU}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"

# ── Preamble: verify required SCPs are reachable ──────
ensure_scp_reachable "primary PACS"   "${PACS_HOST}"  "${PACS_PORT}"  "${PACS_AE}"  "${MY_AE}" || exit 1
ensure_scp_reachable "secondary PACS" "${PACS2_HOST}" "${PACS2_PORT}" "${PACS2_AE}" "${MY_AE}" || exit 1

# ── Ensure test data exists ───────────────────────────
if [ ! -d "${TEST_DATA_DIR}/ct" ] || [ "$(find "${TEST_DATA_DIR}" -name '*.dcm' 2>/dev/null | wc -l)" -eq 0 ]; then
    if [ -x /usr/local/bin/generate-test-data.sh ]; then
        echo "Generating test data..."
        /usr/local/bin/generate-test-data.sh "${TEST_DATA_DIR}"
    else
        echo "ERROR: No test data found and generate-test-data.sh not available"
        exit 1
    fi
fi

# ── Require both PACS to start empty (verification-only) ─────
ensure_clean_pacs "${PACS_HOST}"  "${PACS_PORT}"  "${PACS_AE}"  "${MY_AE}" || exit 1
ensure_clean_pacs "${PACS2_HOST}" "${PACS2_PORT}" "${PACS2_AE}" "${MY_AE}" || exit 1

CT_COUNT=$(find "${TEST_DATA_DIR}/ct" -name "*.dcm" 2>/dev/null | wc -l)
MR_COUNT=$(find "${TEST_DATA_DIR}/mr" -name "*.dcm" 2>/dev/null | wc -l)
CR_COUNT=$(find "${TEST_DATA_DIR}/cr" -name "*.dcm" 2>/dev/null | wc -l)
TOTAL_FILES=$((CT_COUNT + MR_COUNT + CR_COUNT))

print_header "C-STORE Tests"
echo "  Test data: ${TOTAL_FILES} files (CT:${CT_COUNT} MR:${MR_COUNT} CR:${CR_COUNT})"
echo ""

run_store_test() {
    local description="$1"
    shift
    TEST_TOTAL=$((TEST_TOTAL + 1))

    local rc=0 output
    output=$("$@" 2>&1) || rc=$?
    if [ "${rc}" -eq 0 ] && grep -Eq 'Store Response.*Success' <<<"${output}"; then
        print_pass "C-STORE: ${description}"
        TEST_PASSED=$((TEST_PASSED + 1))
        return 0
    fi
    print_fail "C-STORE: ${description} (rc=${rc})"
    print_verbose "${output}"
    TEST_FAILED=$((TEST_FAILED + 1))
    return 1
}

# ── Tests ─────────────────────────────────────────────

# Test 1: Store a single CT image
SINGLE_CT=$(find "${TEST_DATA_DIR}/ct" -name "*.dcm" 2>/dev/null | sort | head -1)
if [ -z "${SINGLE_CT}" ]; then
    TEST_TOTAL=$((TEST_TOTAL + 1))
    print_fail "C-STORE: single CT image (no CT files found)"
    TEST_FAILED=$((TEST_FAILED + 1))
else
    run_store_test "single CT image to pacs-server" \
        storescu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
            "${PACS_HOST}" "${PACS_PORT}" "${SINGLE_CT}" || true
fi

# Test 2: Store all CT images
run_store_test "all CT images (${CT_COUNT} files) to pacs-server" \
    storescu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
        +sd +r "${PACS_HOST}" "${PACS_PORT}" "${TEST_DATA_DIR}/ct/" || true

# Test 3: Store all MR images
run_store_test "all MR images (${MR_COUNT} files) to pacs-server" \
    storescu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
        +sd +r "${PACS_HOST}" "${PACS_PORT}" "${TEST_DATA_DIR}/mr/" || true

# Test 4: Store all CR images
run_store_test "all CR images (${CR_COUNT} files) to pacs-server" \
    storescu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
        +sd +r "${PACS_HOST}" "${PACS_PORT}" "${TEST_DATA_DIR}/cr/" || true

# Test 5: Store to secondary PACS
run_store_test "CT images to pacs-server-2 (${PACS2_AE})" \
    storescu -v -aet "${MY_AE}" -aec "${PACS2_AE}" \
        +sd +r "${PACS2_HOST}" "${PACS2_PORT}" "${TEST_DATA_DIR}/ct/" || true

# Test 6: Verify primary PACS exact study and instance counts via C-FIND
TEST_TOTAL=$((TEST_TOTAL + 1))
FIND_RC=0
FIND_OUTPUT=$(findscu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
    -S "${PACS_HOST}" "${PACS_PORT}" \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="*" \
    -k StudyInstanceUID 2>&1 | tr -d '\0') || FIND_RC=$?
STUDY_COUNT=$(count_find_responses "${FIND_OUTPUT}")

INST_COUNT=0
INST_OK=true
while IFS=':' read -r q_study q_series; do
    pair_rc=0
    pair_out=$(findscu -v -aet "${MY_AE}" -aec "${PACS_AE}" \
        -S "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=IMAGE \
        -k StudyInstanceUID="${q_study}" \
        -k SeriesInstanceUID="${q_series}" \
        -k SOPInstanceUID 2>&1 | tr -d '\0') || pair_rc=$?
    pair_matches=$(count_find_responses "${pair_out}")
    INST_COUNT=$((INST_COUNT + pair_matches))
    if [ "${pair_rc}" -ne 0 ] || ! grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${pair_out}"; then
        INST_OK=false
    fi
done <<EOF
${MANIFEST_CT_STUDY_UID}:${MANIFEST_CT_SERIES_UID}
${MANIFEST_MR_STUDY_UID}:${MANIFEST_MR_T1_SERIES_UID}
${MANIFEST_MR_STUDY_UID}:${MANIFEST_MR_T2_SERIES_UID}
${MANIFEST_CR_STUDY_UID}:${MANIFEST_CR_SERIES_UID}
EOF

if [ "${FIND_RC}" -eq 0 ] && [ "${INST_OK}" = true ] \
   && grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${FIND_OUTPUT}" \
   && [ "${STUDY_COUNT}" -eq "${MANIFEST_STUDY_COUNT}" ] \
   && [ "${INST_COUNT}" -eq "${MANIFEST_TOTAL_COUNT}" ]; then
    print_pass "C-STORE: primary PACS verified via C-FIND (${STUDY_COUNT} studies, ${INST_COUNT} instances)"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-STORE: primary PACS verification (studies=${STUDY_COUNT}/${MANIFEST_STUDY_COUNT}, instances=${INST_COUNT}/${MANIFEST_TOTAL_COUNT}, rc=${FIND_RC}, inst_ok=${INST_OK})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 7: Verify secondary PACS indexed CT instances via C-FIND
TEST_TOTAL=$((TEST_TOTAL + 1))
PACS2_RC=0
PACS2_OUT=$(findscu -v -aet "${MY_AE}" -aec "${PACS2_AE}" \
    -S "${PACS2_HOST}" "${PACS2_PORT}" \
    -k QueryRetrieveLevel=IMAGE \
    -k StudyInstanceUID="${MANIFEST_CT_STUDY_UID}" \
    -k SeriesInstanceUID="${MANIFEST_CT_SERIES_UID}" \
    -k SOPInstanceUID 2>&1 | tr -d '\0') || PACS2_RC=$?
PACS2_COUNT=$(count_find_responses "${PACS2_OUT}")
if [ "${PACS2_RC}" -eq 0 ] \
   && grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${PACS2_OUT}" \
   && [ "${PACS2_COUNT}" -eq "${MANIFEST_CT_COUNT}" ]; then
    print_pass "C-STORE: secondary PACS verified via C-FIND (${PACS2_COUNT} CT instances)"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "C-STORE: secondary PACS verification (CT instances=${PACS2_COUNT}/${MANIFEST_CT_COUNT}, rc=${PACS2_RC})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# ── Summary ───────────────────────────────────────────
print_summary "C-STORE"
[ "${TEST_FAILED}" -eq 0 ]
