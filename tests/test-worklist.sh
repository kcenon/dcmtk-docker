#!/bin/bash
set -euo pipefail

# Modality Worklist (MWL) Test
# Queries the wlmscpfs MWL SCP with `findscu -v -W` (Modality Worklist
# Information Model) and verifies exact counts, patient identities, and clean
# zero-match queries (#141).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"

# ── Configuration ─────────────────────────────────────
WLM_HOST="${WLM_HOST:-mwl-server}"
WLM_PORT="${WLM_PORT:-11112}"
WLM_AE="${WLM_AE_TITLE:-DCMTK_WLM}"
MY_AE="${AE_TITLE:-TEST_SCU}"

# Run a verbose worklist query and require exit 0, final Success, and exact count.
# Usage: run_mwl_test "description" expected_count <findscu args...>
run_mwl_test() {
    local description="$1"
    local expected_count="$2"
    shift 2
    TEST_TOTAL=$((TEST_TOTAL + 1))

    local rc=0 output count final=missing
    output=$("$@" 2>&1 | tr -d '\0') || rc=$?
    count=$(count_find_responses "${output}")
    if grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${output}"; then
        final=success
    fi

    if [ "${rc}" -eq 0 ] && [ "${final}" = success ] && [ "${count}" -eq "${expected_count}" ]; then
        print_pass "MWL: ${description} (found ${count}, expected ${expected_count})"
        TEST_PASSED=$((TEST_PASSED + 1))
        return 0
    fi
    print_fail "MWL: ${description} (exit ${rc}, final ${final}, found ${count}, expected ${expected_count})"
    if [ "${VERBOSE}" = "true" ]; then
        echo "${output}" | tail -10 | while IFS= read -r line; do print_verbose "${line}"; done
    fi
    TEST_FAILED=$((TEST_FAILED + 1))
    return 1
}

# ── Preamble: MWL server reachable ────────────────────
ensure_scp_reachable "MWL server" "${WLM_HOST}" "${WLM_PORT}" "${WLM_AE}" "${MY_AE}" || exit 1

print_header "Modality Worklist (MWL) Tests"

# Test 1: universal query returns every scheduled step (exact manifest study count).
run_mwl_test "universal query returns all scheduled steps" "${MANIFEST_STUDY_COUNT}" \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0010,0020" -k "0040,0100" || true

# Test 2: filter by Modality (CT) returns exactly the CT scheduled step.
run_mwl_test "filter by Modality ${MANIFEST_CT_MODALITY}" 1 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0040,0100[0].0008,0060=${MANIFEST_CT_MODALITY}" || true

# Test 3: filter by Modality (MR) returns exactly the MR scheduled step.
run_mwl_test "filter by Modality ${MANIFEST_MR_MODALITY}" 1 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0040,0100[0].0008,0060=${MANIFEST_MR_MODALITY}" || true

# Test 4: filter by ScheduledStationAETitle returns all (shared station).
run_mwl_test "filter by ScheduledStationAETitle ${MANIFEST_WLM_STATION_AE}" "${MANIFEST_STUDY_COUNT}" \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0040,0100[0].0040,0001=${MANIFEST_WLM_STATION_AE}" || true

# Test 5: universal query returns all 3 manifest patient identities and station AE.
TEST_TOTAL=$((TEST_TOTAL + 1))
ALL_RC=0
ALL_OUT=$(findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
    -k "0010,0010" -k "0010,0020" \
    -k "0040,0100[0].0008,0060" -k "0040,0100[0].0040,0001" -k "0040,0100[0].0040,0002" \
    2>&1 | tr -d '\0') || ALL_RC=$?
if [ "${ALL_RC}" -eq 0 ] \
   && grep -q "${MANIFEST_CT_PATIENT_ID}" <<<"${ALL_OUT}" \
   && grep -q "${MANIFEST_MR_PATIENT_ID}" <<<"${ALL_OUT}" \
   && grep -q "${MANIFEST_CR_PATIENT_ID}" <<<"${ALL_OUT}" \
   && grep -q "${MANIFEST_WLM_STATION_AE}" <<<"${ALL_OUT}" \
   && grep -q "${MANIFEST_CT_STUDY_DATE}" <<<"${ALL_OUT}"; then
    print_pass "MWL: worklist items carry all 3 manifest patients, station AE, and study date"
    TEST_PASSED=$((TEST_PASSED + 1))
else
    print_fail "MWL: worklist items missing expected patient or scheduled-step attributes (rc=${ALL_RC})"
    TEST_FAILED=$((TEST_FAILED + 1))
fi

# Test 6: negative - a nonexistent modality returns 0 worklist items with exit 0 + Success (#141).
run_mwl_test "nonexistent modality returns 0 worklist items" 0 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0040,0100[0].0008,0060=ZZ" || true

# Test 7: filter by ScheduledProcedureStepStartDate closed range (CT 20240115 + MR 20240220; excludes CR 20240310).
run_mwl_test "filter by ScheduledProcedureStepStartDate closed range 20240101-20240228" 2 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0040,0100[0].0040,0002=20240101-20240228" || true

# Test 8a: filter by PatientName wildcard returns only DOE^JOHN.
run_mwl_test "filter by PatientName wildcard DOE*" 1 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010=DOE*" -k "0040,0100[0].0008,0060" || true

# Test 8b: filter by AccessionNumber returns only the CR scheduled step.
run_mwl_test "filter by AccessionNumber ${MANIFEST_CR_ACCESSION}" 1 \
    findscu -v -W -aet "${MY_AE}" -aec "${WLM_AE}" "${WLM_HOST}" "${WLM_PORT}" \
        -k "0010,0010" -k "0008,0050=${MANIFEST_CR_ACCESSION}" -k "0040,0100[0].0008,0060" || true

# ── Summary ───────────────────────────────────────────
print_summary "MWL"
[ "${TEST_FAILED}" -eq 0 ]
