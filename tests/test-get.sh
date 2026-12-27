#!/usr/bin/env bash
set -euo pipefail

# C-GET returns C-STORE sub-operations on the requesting association; it does
# not need a receiver service, listening port, or C-MOVE destination entry.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/test-helpers.sh
source "${SCRIPT_DIR}/test-helpers.sh"
# shellcheck source=tests/integrity-helpers.sh
source "${SCRIPT_DIR}/integrity-helpers.sh"
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
MY_AE="${AE_TITLE:-TEST_SCU}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"

print_header 'C-GET Retrieval Tests'
ensure_scp_reachable 'source PACS' "$PACS_HOST" "$PACS_PORT" "$PACS_AE" "$MY_AE" || exit 1
ensure_pacs_data "$PACS_HOST" "$PACS_PORT" "$PACS_AE" "$MY_AE" "$TEST_DATA_DIR"
rm -rf /tmp/c-get-* 2>/dev/null || true
WORK=$(mktemp -d /tmp/c-get-XXXXXX)
echo "C-GET evidence: ${WORK}"

get_study() {
    local study="$1" output="$2" log="$3"
    timeout 60 getscu -v -S -to 5 -ta 10 -td 20 -aet "$MY_AE" -aec "$PACS_AE" \
        -od "$output" "$PACS_HOST" "$PACS_PORT" \
        -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=$study" > "$log" 2>&1 || return 1
    grep -Eq 'Received C-GET Response \(Success\)' "$log"
}

check_count() {
    local dir="$1" expected="$2" actual
    actual=$(find "$dir" -type f | wc -l) || return 1
    [ "$actual" -eq "$expected" ] || {
        echo "Expected ${expected} received instances, got ${actual}" >&2
        return 1
    }
}

check_content() {
    local dir="$1" expected="$2" output="$3" file
    # getscu names files by SOP class/UID without a .dcm suffix. Normalize only
    # names in this fresh directory so the shared manifest reader sees them.
    find "$dir" -type f ! -name '*.dcm' -print0 > "${output}.rename" || return 1
    while IFS= read -r -d '' file; do mv "$file" "${file}.dcm" || return 1; done < "${output}.rename"
    dicom_manifest "$output" "$dir" || return 1
    diff -u "$expected" "$output"
}

get_series() {
    local study="$1" series="$2" output="$3" log="$4"
    timeout 60 getscu -v -S -to 5 -ta 10 -td 20 -aet "$MY_AE" -aec "$PACS_AE" \
        -od "$output" "$PACS_HOST" "$PACS_PORT" \
        -k QueryRetrieveLevel=SERIES -k "StudyInstanceUID=$study" \
        -k "SeriesInstanceUID=$series" > "$log" 2>&1 || return 1
    grep -Eq 'Received C-GET Response \(Success\)' "$log"
}

get_image() {
    local study="$1" series="$2" sop="$3" output="$4" log="$5"
    timeout 60 getscu -v -S -to 5 -ta 10 -td 20 -aet "$MY_AE" -aec "$PACS_AE" \
        -od "$output" "$PACS_HOST" "$PACS_PORT" \
        -k QueryRetrieveLevel=IMAGE -k "StudyInstanceUID=$study" \
        -k "SeriesInstanceUID=$series" -k "SOPInstanceUID=$sop" > "$log" 2>&1 || return 1
    grep -Eq 'Received C-GET Response \(Success\)' "$log"
}

for modality in ct mr cr; do
    case "$modality" in
        ct) study="$MANIFEST_CT_STUDY_UID"; count="$MANIFEST_CT_COUNT" ;;
        mr) study="$MANIFEST_MR_STUDY_UID"; count="$MANIFEST_MR_COUNT" ;;
        cr) study="$MANIFEST_CR_STUDY_UID"; count="$MANIFEST_CR_COUNT" ;;
    esac
    mkdir "${WORK}/${modality}"
    expected="${WORK}/${modality}-expected.tsv"
    dicom_manifest "$expected" "${TEST_DATA_DIR}/${modality}"
    if [ "$(wc -l < "$expected")" -ne "$count" ]; then
        print_fail "C-GET: ${modality} source fixtures disagree with the manifest count"
        exit 1
    fi
    run_test "${modality} study returns final Success" 'C-GET' get_study \
        "$study" "${WORK}/${modality}" "${WORK}/${modality}.log" || true
    run_test "${modality} study has exactly ${count} instances" 'C-GET' check_count \
        "${WORK}/${modality}" "$count" || true
    run_test "${modality} exact SOP UIDs, metadata and full PixelData" 'C-GET' check_content \
        "${WORK}/${modality}" "$expected" "${WORK}/${modality}-actual.tsv" || true
done

mkdir -p "${WORK}/mr-t1" "${WORK}/mr-t1-src"
cp "${TEST_DATA_DIR}/mr/mr_pat002_s1_"*.dcm "${WORK}/mr-t1-src/"
dicom_manifest "${WORK}/mr-t1-expected.tsv" "${WORK}/mr-t1-src"
run_test 'mr T1 series (SERIES level) returns final Success' 'C-GET' get_series \
    "$MANIFEST_MR_STUDY_UID" "$MANIFEST_MR_T1_SERIES_UID" "${WORK}/mr-t1" "${WORK}/mr-t1.log" || true
run_test "mr T1 series has exactly ${MANIFEST_MR_T1_COUNT} instances" 'C-GET' check_count \
    "${WORK}/mr-t1" "$MANIFEST_MR_T1_COUNT" || true
run_test 'mr T1 series exact SOP UIDs, metadata and full PixelData' 'C-GET' check_content \
    "${WORK}/mr-t1" "${WORK}/mr-t1-expected.tsv" "${WORK}/mr-t1-actual.tsv" || true

mkdir -p "${WORK}/cr-img1" "${WORK}/cr-img1-src"
cp "${TEST_DATA_DIR}/cr/cr_pat003_1.dcm" "${WORK}/cr-img1-src/"
dicom_manifest "${WORK}/cr-img1-expected.tsv" "${WORK}/cr-img1-src"
run_test 'cr single instance (IMAGE level) returns final Success' 'C-GET' get_image \
    "$MANIFEST_CR_STUDY_UID" "$MANIFEST_CR_SERIES_UID" "${MANIFEST_CR_SERIES_UID}.1" \
    "${WORK}/cr-img1" "${WORK}/cr-img1.log" || true
run_test 'cr single instance (IMAGE level) has exactly 1 instance' 'C-GET' check_count \
    "${WORK}/cr-img1" 1 || true
run_test 'cr single instance exact SOP UID, metadata and full PixelData' 'C-GET' check_content \
    "${WORK}/cr-img1" "${WORK}/cr-img1-expected.tsv" "${WORK}/cr-img1-actual.tsv" || true

mkdir -p "${WORK}/nonexistent"
run_test 'nonexistent study returns final Success' 'C-GET' get_study \
    "$MANIFEST_NONEXISTENT_STUDY_UID" "${WORK}/nonexistent" "${WORK}/nonexistent.log" || true
run_test 'nonexistent study receives 0 instances' 'C-GET' check_count \
    "${WORK}/nonexistent" 0 || true

print_summary 'C-GET'
[ "$TEST_FAILED" -eq 0 ]
