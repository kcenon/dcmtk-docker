#!/bin/bash
set -uo pipefail

# Deep Protocol & Capability Coverage Test Suite
# Exercises DICOM composite IODs (RGB Secondary Capture, Multi-Frame US,
# Basic Text SR, Encapsulated PDF), UTF-8 SpecificCharacterSet (ISO_IR 192),
# Private Tags, small MaxPDUSize fragmentation, List-of-UID & DA/TM ranges,
# C-FIND-CANCEL, negative unsupported TS / unknown SOP Class rejection,
# duplicate SOP Instance UID overwrite semantics, and parallel bursts.
#
# Keep this file pure ASCII; non-ASCII UTF-8 bytes are generated at runtime
# via perl hex escapes.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test-helpers.sh"
source "${SCRIPT_DIR}/integrity-helpers.sh"

# -- Configuration -----------------------------------------------------------
PACS_HOST="${PACS_HOST:-pacs-server}"
PACS_PORT="${PACS_PORT:-11112}"
PACS_AE="${PACS_AE_TITLE:-DCMTK_PACS}"
STORESCP_HOST="${STORESCP_HOST:-storescp-receiver}"
STORESCP_PORT="${STORESCP_PORT:-${PACS_PORT}}"
STORESCP_AE="${STORESCP_AE_TITLE:-STORE_SCP}"
MY_AE="${AE_TITLE:-TEST_SCU}"
OID_ROOT="${OID_ROOT:-${DEFAULT_OID_ROOT}}"
NS_ROOT="${MANIFEST_OID_ROOT}.70"
print_verbose "OID_ROOT=${OID_ROOT}"
RECEIVER_STORAGE_DIR="$(receiver_storage_dir)"
MOVE_SETTLE_TIMEOUT="${MOVE_SETTLE_TIMEOUT:-10}"
TLS_ENABLED="${TLS_ENABLED:-false}"
TLS_CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"

WORK=$(mktemp -d /tmp/protocol-coverage-XXXXXX)
QUOTA_SCP_PID=""
cleanup_protocol_coverage() {
    if [ -n "${QUOTA_SCP_PID}" ]; then
        kill "${QUOTA_SCP_PID}" 2>/dev/null || true
        wait "${QUOTA_SCP_PID}" 2>/dev/null || true
        QUOTA_SCP_PID=""
    fi
    rm -rf "${WORK}"
}
trap cleanup_protocol_coverage EXIT

print_header "Deep Protocol & Capability Coverage Tests"

TLS_SCU_ARGS=()
if [ "${TLS_ENABLED}" = "true" ]; then
    for cert_file in client-key.pem client-cert.pem ca-cert.pem; do
        if [ ! -s "${TLS_CERT_DIR}/${cert_file}" ]; then
            print_fail "Protocol: TLS_ENABLED=true but missing ${TLS_CERT_DIR}/${cert_file}"
            exit 1
        fi
    done
    TLS_SCU_ARGS=(
        +tls "${TLS_CERT_DIR}/client-key.pem" "${TLS_CERT_DIR}/client-cert.pem"
        +cf "${TLS_CERT_DIR}/ca-cert.pem" -rc
    )
fi

proto_ensure_reachable() {
    local label="$1" scp_host="$2" scp_port="$3" scp_ae="$4" my_ae="$5"
    if echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${my_ae}" -aec "${scp_ae}" -to 5 \
            "${scp_host}" "${scp_port}" >/dev/null 2>&1; then
        echo "  preamble: ${label} (${scp_ae}@${scp_host}:${scp_port}) reachable"
        return 0
    fi
    echo "ERROR: preamble: ${label} (${scp_ae}@${scp_host}:${scp_port}) NOT reachable" >&2
    return 1
}

# -- Preamble: verify required SCPs are reachable ----------------------------
proto_ensure_reachable "primary PACS" "${PACS_HOST}" "${PACS_PORT}" "${PACS_AE}" "${MY_AE}" || exit 1
proto_ensure_reachable "storescp-receiver" "${STORESCP_HOST}" "${STORESCP_PORT}" "${STORESCP_AE}" "${MY_AE}" || exit 1

# -- Shared Helpers ----------------------------------------------------------
record_pass() {
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_PASSED=$((TEST_PASSED + 1))
    print_pass "Protocol: $1"
}

record_fail() {
    TEST_TOTAL=$((TEST_TOTAL + 1))
    TEST_FAILED=$((TEST_FAILED + 1))
    print_fail "Protocol: $1"
}

write_base_dump() {
    local outfile="$1" sop_class="$2" sop_uid="$3" study_uid="$4" series_uid="$5"
    local pid="$6" pname="$7" modality="$8" study_desc="$9" series_desc="${10}"
    local charset="${11:-ISO_IR 100}"
    cat >"${outfile}" <<EOF
(0008,0005) CS [${charset}]
(0008,0016) UI [${sop_class}]
(0008,0018) UI [${sop_uid}]
(0008,0020) DA [20250115]
(0008,0030) TM [120000]
(0008,0050) SH [ACC_${pid}]
(0008,0060) CS [${modality}]
(0008,0090) PN [REFERRING^DOC]
(0008,1030) LO [${study_desc}]
(0008,103e) LO [${series_desc}]
(0010,0010) PN [${pname}]
(0010,0020) LO [${pid}]
(0010,0030) DA [19800101]
(0010,0040) CS [O]
(0020,000d) UI [${study_uid}]
(0020,000e) UI [${series_uid}]
(0020,0010) SH [${pid}]
(0020,0011) IS [1]
(0020,0013) IS [1]
EOF
}

build_and_validate_dcm() {
    local label="$1" dump_file="$2" dcm_file="$3"
    if dump2dcm "${dump_file}" "${dcm_file}" >"${dump_file}.d2d.log" 2>&1 \
       && [ -s "${dcm_file}" ] \
       && dcmftest "${dcm_file}" >/dev/null 2>&1; then
        record_pass "${label}: dump2dcm + dcmftest valid"
        return 0
    fi
    record_fail "${label}: dump2dcm or dcmftest failed"
    tail -n 10 "${dump_file}.d2d.log" >&2 || true
    return 1
}

proto_store() {
    local label="$1" dcm_file="$2" log_file="$3"
    shift 3
    local rc=0
    timeout 30 storescu -v ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" "$@" \
        "${PACS_HOST}" "${PACS_PORT}" "${dcm_file}" >"${log_file}" 2>&1 || rc=$?
    if [ "${rc}" -eq 0 ] && grep -Eq 'Store Response.*Success' "${log_file}"; then
        record_pass "${label}: storescu accepted"
        return 0
    fi
    record_fail "${label}: storescu failed (rc=${rc})"
    tail -n 10 "${log_file}" >&2 || true
    return 1
}

proto_find_count() {
    local label="$1" expected="$2" level="$3" log_file="$4"
    shift 4
    local rc=0 output count final=missing
    output=$(timeout 30 findscu -v -S -to 5 ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" \
        "${PACS_HOST}" "${PACS_PORT}" -k "QueryRetrieveLevel=${level}" "$@" 2>&1 | tr -d '\0') || rc=$?
    printf '%s\n' "${output}" >"${log_file}"
    if grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${output}"; then
        final=success
    fi
    count=$(count_find_responses "${output}")
    if [ "${rc}" -eq 0 ] && [ "${final}" = success ] && [ "${count}" -eq "${expected}" ]; then
        record_pass "${label}: findscu ${level} returned exact ${count}"
        return 0
    fi
    record_fail "${label}: findscu ${level} (rc=${rc}, final=${final}, found=${count}, expected=${expected})"
    tail -n 10 "${log_file}" >&2 || true
    return 1
}

proto_get_study() {
    local label="$1" study_uid="$2" outdir="$3" log_file="$4"
    shift 4
    rm -rf "${outdir}"
    mkdir -p "${outdir}"
    local rc=0 f count=0
    timeout 60 getscu -v -S -to 5 -ta 10 -td 20 ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" \
        "$@" -od "${outdir}" "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${study_uid}" >"${log_file}" 2>&1 || rc=$?
    if [ "${rc}" -eq 0 ] && grep -Eq 'Received C-GET Response \(Success\)' "${log_file}"; then
        while IFS= read -r -d '' f; do
            mv "${f}" "${f}.dcm"
        done < <(find "${outdir}" -type f ! -name '*.dcm' -print0)
        count=$(find "${outdir}" -type f -name '*.dcm' | wc -l | tr -d ' ')
        if [ "${count}" -eq 1 ]; then
            record_pass "${label}: getscu retrieved 1 instance cleanly"
            return 0
        fi
    fi
    record_fail "${label}: getscu failed (rc=${rc}, files=${count})"
    tail -n 10 "${log_file}" >&2 || true
    return 1
}

proto_move_study() {
    local label="$1" study_uid="$2" log_file="$3"
    if [ "${TLS_ENABLED}" = "true" ]; then
        print_skip "Protocol: ${label}: C-MOVE skipped under TLS_ENABLED=true (movescu lacks TLS in DCMTK 3.6.9)"
        return 0
    fi
    receiver_cleanup_storage "${RECEIVER_STORAGE_DIR}" || return 1
    local rc=0 count=0
    timeout 60 movescu -v -S -to 5 -ta 10 -td 20 -aet "${MY_AE}" -aec "${PACS_AE}" \
        -aem "${STORESCP_AE}" "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=STUDY -k "StudyInstanceUID=${study_uid}" >"${log_file}" 2>&1 || rc=$?
    wait_for_receiver_count 1 "${MOVE_SETTLE_TIMEOUT}" "${RECEIVER_STORAGE_DIR}"
    count=$(receiver_dcm_count "${RECEIVER_STORAGE_DIR}")
    if [ "${rc}" -eq 0 ] && grep -Eq '(Final Move Response|Move Response:).*\(Success\)' "${log_file}" && [ "${count}" -eq 1 ]; then
        record_pass "${label}: movescu delivered 1 instance to ${STORESCP_AE}"
        return 0
    fi
    record_fail "${label}: movescu failed (rc=${rc}, receiver_count=${count})"
    tail -n 10 "${log_file}" >&2 || true
    return 1
}

pixel_raw_sha256() {
    local dcm_file="$1" raw_dir="$2"
    rm -rf "${raw_dir}"
    mkdir -p "${raw_dir}"
    dcmdump +W "${raw_dir}" "${dcm_file}" >/dev/null 2>&1 || return 1
    local raw_file
    raw_file=$(find "${raw_dir}" -type f -name '*.raw' -print -quit)
    [ -n "${raw_file}" ] || return 1
    sha256sum "${raw_file}" | awk '{print $1}'
}

# -- Case 1: RGB Secondary Capture (SamplesPerPixel=3, Photometric=RGB) ------
run_case_rgb_sc() {
    local d="${WORK}/case1_rgb" study="${NS_ROOT}.1.1" series="${NS_ROOT}.1.1.1" sop="${NS_ROOT}.1.1.1.1"
    mkdir -p "${d}"
    perl -e '
        use strict; use warnings;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        for my $y (0..31) {
            for my $x (0..31) {
                print {$fh} pack("C3", ($x * 8) & 255, ($y * 8) & 255, (($x + $y) * 4) & 255);
            }
        }
        close $fh or die $!;
    ' "${d}/rgb.bin"
    local orig_sha
    orig_sha=$(sha256sum "${d}/rgb.bin" | awk '{print $1}')

    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.7" "${sop}" "${study}" "${series}" \
        "PROTO_RGB" "RGB^PATIENT" "OT" "Protocol RGB SC" "RGB Frame"
    cat >>"${d}/in.dump" <<EOF
(0028,0002) US 3
(0028,0004) CS [RGB]
(0028,0006) US 0
(0028,0010) US 32
(0028,0011) US 32
(0028,0100) US 8
(0028,0101) US 8
(0028,0102) US 7
(0028,0103) US 0
(7fe0,0010) OB =${d}/rgb.bin
EOF
    build_and_validate_dcm "Case 1 RGB SC" "${d}/in.dump" "${d}/in.dcm" || return 1

    if dcm2pnm "${d}/in.dcm" "${d}/out.ppm" >/dev/null 2>&1 && [ -s "${d}/out.ppm" ]; then
        local magic dims
        magic=$(awk 'NR==1{print; exit}' "${d}/out.ppm")
        dims=$(awk 'NR==1{next} /^[[:space:]]*#/{next} {print; exit}' "${d}/out.ppm")
        if [ "${magic}" = "P6" ] && [ "${dims}" = "32 32" ]; then
            record_pass "Case 1 RGB SC: dcm2pnm produced P6 32x32 PPM"
        else
            record_fail "Case 1 RGB SC: dcm2pnm header invalid (magic=${magic}, dims=${dims})"
        fi
    else
        record_fail "Case 1 RGB SC: dcm2pnm failed"
    fi

    proto_store "Case 1 RGB SC" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_find_count "Case 1 RGB SC" 1 STUDY "${d}/find.log" -k "StudyInstanceUID=${study}" -k SOPClassesInStudy || return 1
    proto_get_study "Case 1 RGB SC" "${study}" "${d}/get" "${d}/get.log" || return 1

    local recv_dcm recv_dump recv_sha
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump -Un +P 0028,0002 +P 0028,0004 +P 0028,0006 "${recv_dcm}" 2>/dev/null || true)
    recv_sha=$(pixel_raw_sha256 "${recv_dcm}" "${d}/raw" || echo "")
    if grep -q '(0028,0002) US 3' <<<"${recv_dump}" \
       && grep -q '\[RGB\]' <<<"${recv_dump}" \
       && grep -q '(0028,0006) US 0' <<<"${recv_dump}" \
       && [ "${recv_sha}" = "${orig_sha}" ]; then
        record_pass "Case 1 RGB SC: retrieved RGB tags & byte-identical PixelData verified"
    else
        record_fail "Case 1 RGB SC: retrieved metadata or PixelData SHA mismatch (orig=${orig_sha}, recv=${recv_sha})"
    fi
}

# -- Case 2: Multi-Frame Ultrasound (4 frames, 32x32 8-bit) ------------------
run_case_multiframe_us() {
    local d="${WORK}/case2_mf_us" study="${NS_ROOT}.2.1" series="${NS_ROOT}.2.1.1" sop="${NS_ROOT}.2.1.1.1"
    mkdir -p "${d}"
    perl -e '
        use strict; use warnings;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        for my $val (40, 100, 160, 220) {
            print {$fh} (pack("C", $val) x 1024);
        }
        close $fh or die $!;
    ' "${d}/us_mf.bin"
    local orig_sha
    orig_sha=$(sha256sum "${d}/us_mf.bin" | awk '{print $1}')

    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.3.1" "${sop}" "${study}" "${series}" \
        "PROTO_MFUS" "MFUS^PATIENT" "US" "Protocol MultiFrame US" "US 4-Frame Cine"
    cat >>"${d}/in.dump" <<EOF
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0008) IS [4]
(0028,0010) US 32
(0028,0011) US 32
(0028,0100) US 8
(0028,0101) US 8
(0028,0102) US 7
(0028,0103) US 0
(7fe0,0010) OB =${d}/us_mf.bin
EOF
    build_and_validate_dcm "Case 2 MultiFrame US" "${d}/in.dump" "${d}/in.dcm" || return 1

    if dcm2pnm +F 1 "${d}/in.dcm" "${d}/f1.pgm" >/dev/null 2>&1 \
       && dcm2pnm +F 4 "${d}/in.dcm" "${d}/f4.pgm" >/dev/null 2>&1 \
       && [ -s "${d}/f1.pgm" ] && [ -s "${d}/f4.pgm" ]; then
        local h1 h4
        h1=$(sha256sum "${d}/f1.pgm" | awk '{print $1}')
        h4=$(sha256sum "${d}/f4.pgm" | awk '{print $1}')
        if [ "${h1}" != "${h4}" ]; then
            record_pass "Case 2 MultiFrame US: frame 1 and frame 4 render distinctly via dcm2pnm +F"
        else
            record_fail "Case 2 MultiFrame US: frame 1 and frame 4 hashes identical"
        fi
    else
        record_fail "Case 2 MultiFrame US: dcm2pnm +F rendering failed"
    fi

    proto_store "Case 2 MultiFrame US" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_find_count "Case 2 MultiFrame US" 1 STUDY "${d}/find.log" -k "StudyInstanceUID=${study}" || return 1
    proto_move_study "Case 2 MultiFrame US" "${study}" "${d}/move.log" || return 1
    proto_get_study "Case 2 MultiFrame US" "${study}" "${d}/get" "${d}/get.log" || return 1

    local recv_dcm recv_frames recv_sha
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_frames=$(dcmdump -Un +P 0028,0008 "${recv_dcm}" 2>/dev/null || true)
    recv_sha=$(pixel_raw_sha256 "${recv_dcm}" "${d}/raw" || echo "")
    if grep -q '\[4\]' <<<"${recv_frames}" && [ "${recv_sha}" = "${orig_sha}" ]; then
        record_pass "Case 2 MultiFrame US: NumberOfFrames=4 & 4096B PixelData SHA verified"
    else
        record_fail "Case 2 MultiFrame US: retrieved NumberOfFrames/PixelData mismatch (orig=${orig_sha}, recv=${recv_sha})"
    fi
}

# -- Case 3: Basic Text Structured Report (BasicTextSRStorage, no PixelData) -
run_case_basic_sr() {
    local d="${WORK}/case3_sr" study="${NS_ROOT}.3.1" series="${NS_ROOT}.3.1.1" sop="${NS_ROOT}.3.1.1.1"
    mkdir -p "${d}"
    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.88.11" "${sop}" "${study}" "${series}" \
        "PROTO_SR" "SR^PATIENT" "SR" "Protocol BasicTextSR" "Structured Report"
    cat >>"${d}/in.dump" <<'EOF'
(0008,0023) DA [20250115]
(0008,0033) TM [120500]
(0040,a040) CS [CONTAINER]
(0040,a043) SQ
(fffe,e000)
(0008,0100) SH [11528-7]
(0008,0102) SH [LN]
(0008,0104) LO [Radiology Report]
(fffe,e00d)
(fffe,e0dd)
(0040,a050) CS [SEPARATE]
(0040,a491) CS [COMPLETE]
(0040,a493) CS [VERIFIED]
(0040,a730) SQ
(fffe,e000)
(0040,a010) CS [CONTAINS]
(0040,a040) CS [TEXT]
(0040,a043) SQ
(fffe,e000)
(0008,0100) SH [121071]
(0008,0102) SH [DCM]
(0008,0104) LO [Finding]
(fffe,e00d)
(fffe,e0dd)
(0040,a160) UT [No acute cardiopulmonary abnormality.]
(fffe,e00d)
(fffe,e0dd)
EOF
    build_and_validate_dcm "Case 3 BasicTextSR" "${d}/in.dump" "${d}/in.dcm" || return 1
    proto_store "Case 3 BasicTextSR" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_find_count "Case 3 BasicTextSR" 1 SERIES "${d}/find.log" \
        -k "StudyInstanceUID=${study}" -k "Modality=SR" -k SeriesInstanceUID || return 1
    proto_move_study "Case 3 BasicTextSR" "${study}" "${d}/move.log" || return 1
    proto_get_study "Case 3 BasicTextSR" "${study}" "${d}/get" "${d}/get.log" || return 1

    local recv_dcm recv_dump
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump -Un "${recv_dcm}" 2>/dev/null || true)
    if grep -q '1\.2\.840\.10008\.5\.1\.4\.1\.1\.88\.11' <<<"${recv_dump}" \
       && grep -q '\[COMPLETE\]' <<<"${recv_dump}" \
       && grep -q '\[VERIFIED\]' <<<"${recv_dump}" \
       && grep -Fq 'No acute cardiopulmonary abnormality.' <<<"${recv_dump}"; then
        record_pass "Case 3 BasicTextSR: SR SOP class, flags, and text finding preserved"
    else
        record_fail "Case 3 BasicTextSR: retrieved SR missing expected tags or text"
    fi
}

# -- Case 4: UTF-8 SpecificCharacterSet (ISO_IR 192) -------------------------
run_case_utf8_charset() {
    local d="${WORK}/case4_utf8" study="${NS_ROOT}.4.1" series="${NS_ROOT}.4.1.1" sop="${NS_ROOT}.4.1.1.1"
    mkdir -p "${d}"
    local exp_pname exp_sdesc
    exp_pname=$(perl -e 'print "HONG^GILDONG=\xed\x99\x8d^\xea\xb8\xb8\xeb\x8f\x99"')
    exp_sdesc=$(perl -e 'print "M\xc3\x9cLLER UTF8"')

    perl - "${d}/in.dump" "${sop}" "${study}" "${series}" <<'PERL'
use strict; use warnings;
my ($out, $sop, $study, $series) = @ARGV;
my $pname = "HONG^GILDONG=\xed\x99\x8d^\xea\xb8\xb8\xeb\x8f\x99";
my $sdesc = "M\xc3\x9cLLER UTF8";
open my $fh, ">:raw", $out or die $!;
print {$fh} <<"DUMP";
(0008,0005) CS [ISO_IR 192]
(0008,0016) UI [1.2.840.10008.5.1.4.1.1.7]
(0008,0018) UI [$sop]
(0008,0020) DA [20250115]
(0008,0030) TM [121000]
(0008,0050) SH [ACC_UTF8]
(0008,0060) CS [OT]
(0008,1030) LO [$sdesc]
(0008,103e) LO [UTF8 Series]
(0010,0010) PN [$pname]
(0010,0020) LO [PROTO_UTF8]
(0010,0030) DA [19850505]
(0010,0040) CS [M]
(0020,000d) UI [$study]
(0020,000e) UI [$series]
(0020,0010) SH [UTF801]
(0020,0011) IS [1]
(0020,0013) IS [1]
DUMP
close $fh or die $!;
PERL
    build_and_validate_dcm "Case 4 UTF-8 ISO_IR 192" "${d}/in.dump" "${d}/in.dcm" || return 1
    proto_store "Case 4 UTF-8 ISO_IR 192" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_find_count "Case 4 UTF-8 ISO_IR 192" 1 STUDY "${d}/find.log" \
        -k "StudyInstanceUID=${study}" -k SpecificCharacterSet -k PatientName -k StudyDescription || return 1

    if grep -Fq 'ISO_IR 192' "${d}/find.log" && grep -Fq "${exp_pname}" "${d}/find.log"; then
        record_pass "Case 4 UTF-8 ISO_IR 192: C-FIND returned ISO_IR 192 and UTF-8 Hangul PatientName"
    else
        record_fail "Case 4 UTF-8 ISO_IR 192: C-FIND response altered SpecificCharacterSet or UTF-8 bytes"
    fi

    proto_find_count "Case 4 UTF-8 query match" 1 STUDY "${d}/find_utf8.log" \
        -k "SpecificCharacterSet=ISO_IR 192" -k "PatientName=${exp_pname}" -k StudyInstanceUID || return 1
    local utf8_rsp
    utf8_rsp=$(sed -n '/Find Response:/,$p' "${d}/find_utf8.log")
    if grep -Fq "${study}" <<<"${utf8_rsp}"; then
        record_pass "Case 4 UTF-8 ISO_IR 192: UTF-8 Hangul PatientName filter matched target study"
    else
        record_fail "Case 4 UTF-8 ISO_IR 192: UTF-8 Hangul PatientName query missed ${study}"
    fi

    local neg_pname
    neg_pname=$(perl -e 'print "\xea\xb9\x80*"')
    proto_find_count "Case 4 UTF-8 negative non-match" 0 STUDY "${d}/find_utf8_neg.log" \
        -k "SpecificCharacterSet=ISO_IR 192" -k "PatientName=${neg_pname}" -k StudyInstanceUID || return 1

    proto_get_study "Case 4 UTF-8 ISO_IR 192" "${study}" "${d}/get" "${d}/get.log" || return 1
    local recv_dcm recv_dump
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump -Qn +P 0008,0005 +P 0010,0010 +P 0008,1030 "${recv_dcm}" 2>/dev/null || true)
    if grep -Fq 'ISO_IR 192' <<<"${recv_dump}" \
       && grep -Fq "${exp_pname}" <<<"${recv_dump}" \
       && grep -Fq "${exp_sdesc}" <<<"${recv_dump}"; then
        record_pass "Case 4 UTF-8 ISO_IR 192: C-GET object preserved exact UTF-8 bytes"
    else
        record_fail "Case 4 UTF-8 ISO_IR 192: C-GET object lost UTF-8 bytes"
    fi
}

# -- Case 5: Private Tags Preservation ---------------------------------------
run_case_private_tags() {
    local d="${WORK}/case5_priv" study="${NS_ROOT}.5.1" series="${NS_ROOT}.5.1.1" sop="${NS_ROOT}.5.1.1.1"
    mkdir -p "${d}"
    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.7" "${sop}" "${study}" "${series}" \
        "PROTO_PRIV" "PRIVATE^PATIENT" "OT" "Protocol Private Tags" "Private Tags"
    cat >>"${d}/in.dump" <<'EOF'
(0009,0010) LO [KCENON_DCMTK_DOCKER_TEST]
(0009,1001) LO [PRIVATE_TAG_VALUE_01]
(0009,1002) US 42
EOF
    build_and_validate_dcm "Case 5 Private Tags" "${d}/in.dump" "${d}/in.dcm" || return 1
    proto_store "Case 5 Private Tags" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_get_study "Case 5 Private Tags" "${study}" "${d}/get" "${d}/get.log" || return 1

    local recv_dcm recv_dump
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump +P 0009,0010 +P 0009,1001 +P 0009,1002 "${recv_dcm}" 2>/dev/null || true)
    if grep -Fq 'KCENON_DCMTK_DOCKER_TEST' <<<"${recv_dump}" \
       && grep -Fq 'PRIVATE_TAG_VALUE_01' <<<"${recv_dump}" \
       && grep -qE '\(0009,1002\).*42' <<<"${recv_dump}"; then
        record_pass "Case 5 Private Tags: creator, value, and US integer preserved"
    else
        record_fail "Case 5 Private Tags: private element missing or altered"
    fi
}

# -- Case 6: Small MaxPDUSize Fragmentation (--max-pdu 4096) -----------------
run_case_small_pdu() {
    local d="${WORK}/case6_pdu" study="${NS_ROOT}.6.1" series="${NS_ROOT}.6.1.1" sop="${NS_ROOT}.6.1.1.1"
    mkdir -p "${d}/src" "${d}/get"
    perl -e '
        use strict; use warnings;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        my @row = map { int(($_ * 4095) / 127) } (0..127);
        my $bytes = pack("v*", @row);
        print {$fh} ($bytes x 128);
        close $fh or die $!;
    ' "${d}/pdu.bin"

    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.2" "${sop}" "${study}" "${series}" \
        "PROTO_PDU" "PDU^PATIENT" "CT" "Protocol Small PDU" "128x128 CT"
    cat >>"${d}/in.dump" <<EOF
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0010) US 128
(0028,0011) US 128
(0028,0100) US 16
(0028,0101) US 12
(0028,0102) US 11
(0028,0103) US 0
(7fe0,0010) OW =${d}/pdu.bin
EOF
    build_and_validate_dcm "Case 6 Small PDU" "${d}/in.dump" "${d}/src/in.dcm" || return 1
    proto_store "Case 6 Small PDU" "${d}/src/in.dcm" "${d}/store.log" --max-pdu 4096 || return 1
    proto_get_study "Case 6 Small PDU" "${study}" "${d}/get" "${d}/get.log" --max-pdu 4096 || return 1

    dicom_manifest "${d}/src.tsv" "${d}/src" >/dev/null
    dicom_manifest "${d}/get.tsv" "${d}/get" >/dev/null
    if diff -u "${d}/src.tsv" "${d}/get.tsv" >/dev/null 2>&1; then
        record_pass "Case 6 Small PDU: 4096B PDU fragmentation round-trip manifest identical"
    else
        record_fail "Case 6 Small PDU: manifest diff after 4096B PDU round-trip"
    fi
}

# -- Case 7: Negative Unsupported Transfer Syntax Rejection ------------------
run_case_unsupported_ts() {
    local d="${WORK}/case7_unsup_ts" study="${NS_ROOT}.7.1" series="${NS_ROOT}.7.1.1" sop="${NS_ROOT}.7.1.1.1"
    mkdir -p "${d}"
    perl -e '
        use strict; use warnings;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        my @row = map { ($_ * 64) & 4095 } (0..31);
        print {$fh} (pack("v*", @row) x 32);
        close $fh or die $!;
    ' "${d}/ct32.bin"

    write_base_dump "${d}/in.dump" "1.2.840.10008.5.1.4.1.1.2" "${sop}" "${study}" "${series}" \
        "PROTO_UNSUP" "UNSUP^PATIENT" "CT" "Protocol Unsupported TS" "Compressed CT"
    cat >>"${d}/in.dump" <<EOF
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0010) US 32
(0028,0011) US 32
(0028,0100) US 16
(0028,0101) US 12
(0028,0102) US 11
(0028,0103) US 0
(7fe0,0010) OW =${d}/ct32.bin
EOF
    build_and_validate_dcm "Case 7 Unsupported TS" "${d}/in.dump" "${d}/in.dcm" || return 1

    local active_ts="${DICOM_TRANSFER_SYNTAX:-uncompressed}"
    local propose_flag="-xr" ts_name="RLE Lossless"
    local -a codec=(dcmcrle)
    if [ "${active_ts}" = "rle-lossless" ]; then
        codec=(dcmcjpeg +e1)
        propose_flag="-xs"
        ts_name="JPEG Lossless"
    fi

    if ! timeout 30 "${codec[@]}" +un "${d}/in.dcm" "${d}/compressed.dcm" >"${d}/codec.log" 2>&1; then
        record_fail "Case 7 Unsupported TS: ${ts_name} encode failed"
        return 1
    fi

    local rc=0
    timeout 30 storescu -d -R +C "${propose_flag}" -to 5 \
        ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" "${PACS_HOST}" "${PACS_PORT}" \
        "${d}/compressed.dcm" >"${d}/reject.log" 2>&1 || rc=$?
    if [ "${rc}" -ne 0 ] && ! grep -Eq 'DIMSE Status[[:space:]]*: 0x0000: Success' "${d}/reject.log"; then
        record_pass "Case 7 Unsupported TS: ${ts_name} rejected cleanly (rc=${rc})"
    else
        record_fail "Case 7 Unsupported TS: ${ts_name} unexpectedly succeeded (rc=${rc})"
    fi

    proto_find_count "Case 7 Unsupported TS" 0 STUDY "${d}/find.log" -k "StudyInstanceUID=${study}" || true

    if echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" -to 5 "${PACS_HOST}" "${PACS_PORT}" >/dev/null 2>&1; then
        record_pass "Case 7 Unsupported TS: PACS stays healthy after TS rejection"
    else
        record_fail "Case 7 Unsupported TS: PACS unhealthy after TS rejection"
    fi
}

# -- Case 8: Duplicate SOP Instance UID Overwrite Semantics ------------------
run_case_duplicate_overwrite() {
    local d="${WORK}/case8_dup" study="${NS_ROOT}.8.1" series="${NS_ROOT}.8.1.1" sop="${NS_ROOT}.8.1.1.1"
    mkdir -p "${d}"

    write_base_dump "${d}/before.dump" "1.2.840.10008.5.1.4.1.1.7" "${sop}" "${study}" "${series}" \
        "PROTO_DUP8" "OVERWRITE^BEFORE" "OT" "Protocol Duplicate Before" "Dup Series"
    build_and_validate_dcm "Case 8 Dup Before" "${d}/before.dump" "${d}/before.dcm" || return 1
    proto_store "Case 8 Dup Before" "${d}/before.dcm" "${d}/store1.log" || return 1
    proto_find_count "Case 8 Dup Before" 1 STUDY "${d}/find1.log" \
        -k "StudyInstanceUID=${study}" -k PatientName || return 1
    if grep -q 'OVERWRITE\^BEFORE' "${d}/find1.log"; then
        record_pass "Case 8 Dup Before: C-FIND shows OVERWRITE^BEFORE"
    else
        record_fail "Case 8 Dup Before: OVERWRITE^BEFORE absent in initial C-FIND"
    fi

    write_base_dump "${d}/after.dump" "1.2.840.10008.5.1.4.1.1.7" "${sop}" "${study}" "${series}" \
        "PROTO_DUP8" "OVERWRITE^AFTER" "OT" "Protocol Duplicate After" "Dup Series"
    build_and_validate_dcm "Case 8 Dup After" "${d}/after.dump" "${d}/after.dcm" || return 1
    proto_store "Case 8 Dup After" "${d}/after.dcm" "${d}/store2.log" || return 1

    proto_find_count "Case 8 Dup After" 1 IMAGE "${d}/find2_img.log" \
        -k "StudyInstanceUID=${study}" -k "SeriesInstanceUID=${series}" -k SOPInstanceUID || return 1
    proto_find_count "Case 8 Dup After" 1 STUDY "${d}/find2_study.log" \
        -k "StudyInstanceUID=${study}" -k PatientName || return 1

    if grep -q 'OVERWRITE\^AFTER' "${d}/find2_study.log" && ! grep -q 'OVERWRITE\^BEFORE' "${d}/find2_study.log"; then
        record_pass "Case 8 Dup After: STUDY C-FIND reflects overwritten OVERWRITE^AFTER"
    else
        record_fail "Case 8 Dup After: STUDY C-FIND did not reflect OVERWRITE^AFTER cleanly"
        tail -n 15 "${d}/find2_study.log" >&2 || true
    fi

    proto_get_study "Case 8 Dup After" "${study}" "${d}/get" "${d}/get.log" || return 1
    local recv_dcm recv_dump
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump -Qn +P 0010,0010 "${recv_dcm}" 2>/dev/null || true)
    if grep -q 'OVERWRITE\^AFTER' <<<"${recv_dump}" && ! grep -q 'OVERWRITE\^BEFORE' <<<"${recv_dump}"; then
        record_pass "Case 8 Dup After: C-GET retrieved overwritten OVERWRITE^AFTER object"
    else
        record_fail "Case 8 Dup After: C-GET object returned stale PatientName"
    fi
}

# -- Case 9: Encapsulated PDF Storage (1.2.840.10008.5.1.4.1.1.104.1) --------
run_case_encapsulated_pdf() {
    local d="${WORK}/case9_pdf" study="${NS_ROOT}.9.1" series="${NS_ROOT}.9.1.1" sop="${NS_ROOT}.9.1.1.1"
    mkdir -p "${d}"

    # Minimal valid even-length PDF payload so DICOM OB adds no trailing zero pad
    perl -e '
        use strict; use warnings;
        my $pdf = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
                . "2 0 obj<</Type/Pages/Count 0>>endobj\n"
                . "trailer<</Root 1 0 R>>\n%%EOF\n";
        $pdf .= "\n" if (length($pdf) % 2) != 0;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        print {$fh} $pdf;
        close $fh or die $!;
    ' "${d}/report.pdf"
    local orig_sha
    orig_sha=$(sha256sum "${d}/report.pdf" | awk '{print $1}')

    cat >"${d}/in.dump" <<EOF
(0008,0005) CS [ISO_IR 100]
(0008,0016) UI [1.2.840.10008.5.1.4.1.1.104.1]
(0008,0018) UI [${sop}]
(0008,0020) DA [20250115]
(0008,0030) TM [123000]
(0008,0050) SH [ACC_PROTO_PDF]
(0008,0060) CS [DOC]
(0008,0090) PN [REFERRING^DOC]
(0008,1030) LO [Protocol EncapsulatedPDF]
(0008,103e) LO [PDF Report]
(0010,0010) PN [PDF^PATIENT]
(0010,0020) LO [PROTO_PDF]
(0010,0030) DA [19900909]
(0010,0040) CS [O]
(0020,000d) UI [${study}]
(0020,000e) UI [${series}]
(0020,0010) SH [PROTO_PDF]
(0020,0011) IS [1]
(0020,0013) IS [1]
(0042,0010) ST [Diagnostic PDF Report]
(0042,0011) OB =${d}/report.pdf
(0042,0012) LO [application/pdf]
EOF
    build_and_validate_dcm "Case 9 EncapsulatedPDF" "${d}/in.dump" "${d}/in.dcm" || return 1
    proto_store "Case 9 EncapsulatedPDF" "${d}/in.dcm" "${d}/store.log" || return 1
    proto_find_count "Case 9 EncapsulatedPDF" 1 SERIES "${d}/find.log" \
        -k "StudyInstanceUID=${study}" -k "Modality=DOC" -k SeriesInstanceUID || return 1
    proto_move_study "Case 9 EncapsulatedPDF" "${study}" "${d}/move.log" || return 1
    proto_get_study "Case 9 EncapsulatedPDF" "${study}" "${d}/get" "${d}/get.log" || return 1

    local recv_dcm recv_dump recv_sha=""
    recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
    recv_dump=$(dcmdump -Un "${recv_dcm}" 2>/dev/null || true)
    if dcm2pdf "${recv_dcm}" "${d}/out.pdf" >"${d}/dcm2pdf.log" 2>&1 && [ -s "${d}/out.pdf" ]; then
        recv_sha=$(sha256sum "${d}/out.pdf" | awk '{print $1}')
    fi
    if grep -q '1\.2\.840\.10008\.5\.1\.4\.1\.1\.104\.1' <<<"${recv_dump}" \
       && grep -Fq 'application/pdf' <<<"${recv_dump}" \
       && [ "${recv_sha}" = "${orig_sha}" ]; then
        record_pass "Case 9 EncapsulatedPDF: SOP class, MIME type, and PDF SHA verified"
    else
        record_fail "Case 9 EncapsulatedPDF: metadata or PDF payload mismatch (orig=${orig_sha}, recv=${recv_sha})"
    fi
}

# -- Case 10: List-of-UID and DA/TM Range Matching ---------------------------
run_case_uid_list_and_ranges() {
    local d="${WORK}/case10_ranges"
    mkdir -p "${d}"

    # 10a: DICOM List-of-UID matching across two protocol studies
    proto_find_count "Case 10a List-of-UID" 2 STUDY "${d}/uidlist.log" \
        -k "StudyInstanceUID=${NS_ROOT}.1.1\\${NS_ROOT}.2.1" || return 1
    local rsp_section
    rsp_section=$(sed -n '/Find Response:/,$p' "${d}/uidlist.log")
    if grep -Fq "${NS_ROOT}.1.1" <<<"${rsp_section}" \
       && grep -Fq "${NS_ROOT}.2.1" <<<"${rsp_section}" \
       && ! grep -Fq "${NS_ROOT}.3.1" <<<"${rsp_section}"; then
        record_pass "Case 10a List-of-UID: exact two requested UIDs returned"
    else
        record_fail "Case 10a List-of-UID: unexpected UID set in C-FIND response"
    fi

    # 10b: PatientBirthDate (DA) closed range across protocol studies (Case 4=19850505, Case 9=19900909)
    proto_find_count "Case 10b BirthDate Range" 2 STUDY "${d}/dob.log" \
        -k "PatientID=PROTO_*" -k "PatientBirthDate=19840101-19911231" -k StudyInstanceUID || return 1

    # 10c: StudyTime (TM) closed range targeting only Case 4 (121000)
    proto_find_count "Case 10c StudyTime Range" 1 STUDY "${d}/tm.log" \
        -k "PatientID=PROTO_*" -k "StudyTime=120500-122000" -k StudyInstanceUID || return 1
}

# -- Case 11: C-FIND-CANCEL Mid-Stream Termination ---------------------------
run_case_find_cancel() {
    local d="${WORK}/case11_cancel" study="${NS_ROOT}.11.1" series="${NS_ROOT}.11.1.1"
    local tmpl_sop="${NS_ROOT}.11.1.1.1000"
    mkdir -p "${d}/batch"

    write_base_dump "${d}/template.dump" "1.2.840.10008.5.1.4.1.1.7" "${tmpl_sop}" \
        "${study}" "${series}" "PROTO_CANCEL" "CANCEL^PATIENT" "OT" \
        "Protocol Cancel Stream" "Cancel Series"
    build_and_validate_dcm "Case 11 C-FIND-CANCEL template" "${d}/template.dump" "${d}/template.dcm" || return 1

    perl - "${d}/template.dcm" "${d}/batch" "${tmpl_sop}" "${series}" <<'PERL'
use strict; use warnings;
my ($tmpl, $outdir, $old_uid, $series_uid) = @ARGV;
open my $in, "<:raw", $tmpl or die $!;
local $/;
my $blob = <$in>;
close $in or die $!;
for my $i (1001..1250) {
    my $new_uid = "${series_uid}.${i}";
    die "UID length mismatch" unless length($new_uid) == length($old_uid);
    my $copy = $blob;
    my $n = ($copy =~ s/\Q$old_uid\E/$new_uid/g);
    die "Expected 2 UID replacements, got $n" unless $n == 2;
    open my $out, ">:raw", "${outdir}/inst_${i}.dcm" or die $!;
    print {$out} $copy;
    close $out or die $!;
}
PERL

    local sop_check
    sop_check=$(dcmdump -Qn +P 0008,0018 "${d}/batch/inst_1250.dcm" 2>/dev/null || true)
    if dcmftest "${d}/batch/inst_1250.dcm" >/dev/null 2>&1 \
       && grep -Fq "${series}.1250" <<<"${sop_check}"; then
        record_pass "Case 11 C-FIND-CANCEL: generated 250 valid batch instances"
    else
        record_fail "Case 11 C-FIND-CANCEL: batch DICOM clone validation failed"
        return 1
    fi

    local store_rc=0
    timeout 60 storescu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" \
        "${PACS_HOST}" "${PACS_PORT}" "${d}/batch/"*.dcm >"${d}/store.log" 2>&1 || store_rc=$?
    if [ "${store_rc}" -eq 0 ]; then
        record_pass "Case 11 C-FIND-CANCEL: stored 250 batch instances"
    else
        record_fail "Case 11 C-FIND-CANCEL: batch storescu failed (rc=${store_rc})"
        tail -n 10 "${d}/store.log" >&2 || true
        return 1
    fi

    proto_find_count "Case 11 C-FIND-CANCEL baseline" 250 IMAGE "${d}/all.log" \
        -k "StudyInstanceUID=${study}" -k "SeriesInstanceUID=${series}" -k SOPInstanceUID || return 1

    local cancel_out cancel_rc=0 cancel_count
    cancel_out=$(timeout 20 findscu -v -S --cancel 1 --max-pdu 4096 -to 5 \
        ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=IMAGE \
        -k "StudyInstanceUID=${study}" -k "SeriesInstanceUID=${series}" \
        -k SOPInstanceUID -k PatientName -k PatientID \
        -k StudyDescription -k SeriesDescription -k AccessionNumber \
        2>&1 | tr -d '\0') || cancel_rc=$?
    printf '%s\n' "${cancel_out}" >"${d}/cancel.log"
    cancel_count=$(count_find_responses "${cancel_out}")

    if [ "${cancel_rc}" -eq 0 ] \
       && [ "${cancel_count}" -ge 1 ] \
       && [ "${cancel_count}" -lt 250 ] \
       && grep -qiE 'Final Find Response \(Cancel\)|Cancel|0xfe00' <<<"${cancel_out}"; then
        record_pass "Case 11 C-FIND-CANCEL: stopped at ${cancel_count}/250 matches with Cancel status"
    else
        record_fail "Case 11 C-FIND-CANCEL: unexpected cancel behavior (rc=${cancel_rc}, count=${cancel_count}/250)"
        tail -n 15 "${d}/cancel.log" >&2 || true
    fi

    if echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" -to 5 "${PACS_HOST}" "${PACS_PORT}" >/dev/null 2>&1; then
        record_pass "Case 11 C-FIND-CANCEL: PACS stays healthy after C-CANCEL"
    else
        record_fail "Case 11 C-FIND-CANCEL: PACS unhealthy after C-CANCEL"
    fi
    proto_find_count "Case 11 C-FIND-CANCEL follow-up" 1 STUDY "${d}/followup.log" \
        -k "PatientID=PROTO_RGB" -k StudyInstanceUID || true
}

# -- Case 12: Unknown SOP Class Rejection & 12-Association Parallel Burst ----
run_case_unknown_sop_and_burst() {
    local d="${WORK}/case12_sop_burst" study="${NS_ROOT}.12.1" series="${NS_ROOT}.12.1.1" sop="${NS_ROOT}.12.1.1.1"
    mkdir -p "${d}"

    write_base_dump "${d}/in.dump" "${NS_ROOT}.999.1" "${sop}" "${study}" "${series}" \
        "PROTO_BADSOP" "BADSOP^PATIENT" "OT" "Protocol Unknown SOP" "Unknown SOP"
    build_and_validate_dcm "Case 12a Unknown SOP" "${d}/in.dump" "${d}/in.dcm" || return 1

    local rc=0
    timeout 20 storescu -d -to 5 ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" \
        "${PACS_HOST}" "${PACS_PORT}" "${d}/in.dcm" >"${d}/reject.log" 2>&1 || rc=$?
    if [ "${rc}" -ne 0 ] \
       && ! grep -Eq 'Store Response.*Success|DIMSE Status[[:space:]]*: 0x0000: Success' "${d}/reject.log" \
       && grep -qiE 'Presentation Context|Abstract Syntax|Refused|Rejected|Failed' "${d}/reject.log"; then
        record_pass "Case 12a Unknown SOP: unrecognized SOP class rejected cleanly (rc=${rc})"
    else
        record_fail "Case 12a Unknown SOP: unexpected negotiation result (rc=${rc})"
        tail -n 15 "${d}/reject.log" >&2 || true
    fi

    proto_find_count "Case 12a Unknown SOP" 0 STUDY "${d}/find.log" -k "StudyInstanceUID=${study}" || true

    # 12b: Run 12 concurrent associations within MAX_ASSOCIATIONS=16 (headroom for HEALTHCHECK)
    local -a pids=()
    local i failures=0 pid
    for i in $(seq 1 8); do
        echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" -to 15 \
            "${PACS_HOST}" "${PACS_PORT}" >"${d}/echo_${i}.log" 2>&1 &
        pids+=("$!")
    done
    for i in $(seq 1 4); do
        findscu -S -to 15 ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" \
            "${PACS_HOST}" "${PACS_PORT}" -k QueryRetrieveLevel=STUDY \
            -k "PatientID=PROTO_RGB" -k StudyInstanceUID >"${d}/find_${i}.log" 2>&1 &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        if ! wait "${pid}"; then
            failures=$((failures + 1))
        fi
    done

    if [ "${failures}" -eq 0 ]; then
        record_pass "Case 12b Parallel Burst: 12/12 concurrent associations succeeded"
    else
        record_fail "Case 12b Parallel Burst: ${failures}/12 concurrent associations failed"
    fi

    local health_ok=0
    for _ in $(seq 1 10); do
        if echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" -to 5 "${PACS_HOST}" "${PACS_PORT}" >/dev/null 2>&1; then
            health_ok=1
            break
        fi
        sleep 0.2
    done
    if [ "${health_ok}" -eq 1 ]; then
        record_pass "Case 12b Post-Burst Health: PACS responds cleanly after burst"
    else
        record_fail "Case 12b Post-Burst Health: PACS unresponsive after parallel burst"
    fi
}

# -- Case 13: Patient Root (-P) C-GET Retrieval ------------------------------
run_case_patient_root_get() {
    local d="${WORK}/case13_pr_get" exp_sop="${NS_ROOT}.1.1.1.1"
    mkdir -p "${d}/get"

    local rc=0 f count=0
    timeout 60 getscu -v -P -to 5 -ta 10 -td 20 \
        ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" -od "${d}/get" \
        "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=PATIENT -k "PatientID=PROTO_RGB" >"${d}/get.log" 2>&1 || rc=$?

    while IFS= read -r -d '' f; do
        mv "${f}" "${f}.dcm"
    done < <(find "${d}/get" -type f ! -name '*.dcm' -print0)
    count=$(find "${d}/get" -type f -name '*.dcm' | wc -l | tr -d ' ')

    if [ "${rc}" -eq 0 ] \
       && grep -Eq 'Received C-GET Response \(Success\)' "${d}/get.log" \
       && [ "${count}" -eq 1 ]; then
        local recv_dcm recv_dump
        recv_dcm=$(find "${d}/get" -type f -name '*.dcm' -print -quit)
        recv_dump=$(dcmdump -Qn +P 0008,0018 +P 0010,0020 "${recv_dcm}" 2>/dev/null || true)
        if grep -Fq "${exp_sop}" <<<"${recv_dump}" && grep -Fq '[PROTO_RGB]' <<<"${recv_dump}"; then
            record_pass "Case 13 Patient Root C-GET: retrieved exact PROTO_RGB instance"
            return 0
        fi
    fi
    record_fail "Case 13 Patient Root C-GET: retrieval failed (rc=${rc}, count=${count})"
    tail -n 15 "${d}/get.log" >&2 || true
}

# -- Case 14: Negative Invalid QueryRetrieveLevel Rejection ------------------
run_case_invalid_qr_level() {
    local d="${WORK}/case14_invalid_qrl"
    mkdir -p "${d}"
    local out rc=0 matches
    out=$(timeout 20 findscu -v -S -to 5 \
        ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} \
        -aet "${MY_AE}" -aec "${PACS_AE}" "${PACS_HOST}" "${PACS_PORT}" \
        -k QueryRetrieveLevel=INVALID_LEVEL -k StudyInstanceUID 2>&1 | tr -d '\0') || rc=$?
    printf '%s\n' "${out}" >"${d}/invalid_qrl.log"
    matches=$(count_find_responses "${out}")

    if [ "${matches}" -eq 0 ] \
       && ! grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${out}" \
       && grep -qiE 'Failed|UnableToProcess|IdentifierDoesNotMatchSOPClass|Error|Refused|Invalid|Rejected' <<<"${out}"; then
        record_pass "Case 14 Invalid QR Level: QueryRetrieveLevel=INVALID_LEVEL rejected (rc=${rc})"
    else
        record_fail "Case 14 Invalid QR Level: unexpected response (rc=${rc}, matches=${matches})"
        tail -n 15 "${d}/invalid_qrl.log" >&2 || true
    fi

    if echoscu ${TLS_SCU_ARGS[@]+"${TLS_SCU_ARGS[@]}"} -aet "${MY_AE}" -aec "${PACS_AE}" -to 5 "${PACS_HOST}" "${PACS_PORT}" >/dev/null 2>&1; then
        record_pass "Case 14 Invalid QR Level: PACS stays healthy after rejection"
    else
        record_fail "Case 14 Invalid QR Level: PACS unhealthy after rejection"
    fi
}

# -- Case 15: Storage Quota Boundaries (MaxStudies FIFO + MaxBytesPerStudy) --
run_case_storage_quota_boundaries() {
    local d="${WORK}/case15_quota" qport="${QUOTA_TEST_PORT:-21115}" qae="QUOTA_SCP"
    mkdir -p "${d}/db"

    if ! [[ "${qport}" =~ ^[0-9]+$ ]] || [ "${qport}" -lt 1024 ] || [ "${qport}" -gt 65535 ]; then
        record_fail "Case 15 Storage Quota: invalid QUOTA_TEST_PORT=${qport}"
        return 1
    fi
    if nc -z 127.0.0.1 "${qport}" >/dev/null 2>&1; then
        record_fail "Case 15 Storage Quota: port ${qport} is already occupied"
        return 1
    fi

    cat >"${d}/dcmqrscp.cfg" <<EOF
NetworkTCPPort  = ${qport}
MaxPDUSize      = 16384
MaxAssociations = 8

HostTable BEGIN
dummy = (DUMMY_AE, localhost, 11112)
HostTable END

VendorTable BEGIN
"Quota Test" = dummy
VendorTable END

AETable BEGIN
${qae} ${d}/db RW (2, 16kb) ANY
AETable END
EOF

    /usr/local/bin/dcmqrscp --log-level info -c "${d}/dcmqrscp.cfg" "${qport}" \
        >"${d}/scp.log" 2>&1 &
    QUOTA_SCP_PID=$!

    local ready=false
    for _ in $(seq 1 20); do
        kill -0 "${QUOTA_SCP_PID}" 2>/dev/null || break
        if timeout 5 echoscu -to 2 -aet "${MY_AE}" -aec "${qae}" 127.0.0.1 "${qport}" \
                >/dev/null 2>&1; then
            ready=true
            break
        fi
        sleep 0.2
    done
    if [ "${ready}" != true ]; then
        record_fail "Case 15 Storage Quota: ephemeral dcmqrscp failed to start on 127.0.0.1:${qport}"
        tail -n 15 "${d}/scp.log" >&2 || true
        kill "${QUOTA_SCP_PID}" 2>/dev/null || true
        wait "${QUOTA_SCP_PID}" 2>/dev/null || true
        QUOTA_SCP_PID=""
        return 1
    fi

    local i s_study s_series s_sop rc
    for i in 1 2 3; do
        s_study="${NS_ROOT}.15.${i}"
        s_series="${s_study}.1"
        s_sop="${s_series}.1"
        write_base_dump "${d}/s${i}.dump" "1.2.840.10008.5.1.4.1.1.7" "${s_sop}" \
            "${s_study}" "${s_series}" "QUOTA_${i}" "QUOTA^P${i}" "OT" \
            "Quota Study ${i}" "Quota Series ${i}"
        build_and_validate_dcm "Case 15 Study ${i}" "${d}/s${i}.dump" "${d}/s${i}.dcm" || {
            kill "${QUOTA_SCP_PID}" 2>/dev/null || true
            wait "${QUOTA_SCP_PID}" 2>/dev/null || true
            QUOTA_SCP_PID=""
            return 1
        }
        rc=0
        timeout 20 storescu -v -to 5 -aet "${MY_AE}" -aec "${qae}" \
            127.0.0.1 "${qport}" "${d}/s${i}.dcm" >"${d}/store_${i}.log" 2>&1 || rc=$?
        if [ "${rc}" -ne 0 ] || ! grep -Eq 'Store Response.*Success' "${d}/store_${i}.log"; then
            record_fail "Case 15 Storage Quota: small study ${i} store failed (rc=${rc})"
            tail -n 10 "${d}/store_${i}.log" >&2 || true
            kill "${QUOTA_SCP_PID}" 2>/dev/null || true
            wait "${QUOTA_SCP_PID}" 2>/dev/null || true
            QUOTA_SCP_PID=""
            return 1
        fi
        # DCMTK LastRecordedDate has 1-second resolution; separate stores so FIFO order is deterministic.
        if [ "${i}" -lt 3 ]; then
            sleep 1.1
        fi
    done

    local out1 rc1=0 cnt1 out_all rc_all=0 cnt_all
    out1=$(timeout 20 findscu -v -S -to 5 -aet "${MY_AE}" -aec "${qae}" \
        127.0.0.1 "${qport}" -k QueryRetrieveLevel=STUDY \
        -k "StudyInstanceUID=${NS_ROOT}.15.1" 2>&1 | tr -d '\0') || rc1=$?
    cnt1=$(count_find_responses "${out1}")
    if [ "${rc1}" -eq 0 ] \
       && grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${out1}" \
       && [ "${cnt1}" -eq 0 ]; then
        record_pass "Case 15a MaxStudies=2: oldest study 15.1 evicted by FIFO"
    else
        record_fail "Case 15a MaxStudies=2: expected 15.1 evicted (rc=${rc1}, count=${cnt1})"
    fi

    out_all=$(timeout 20 findscu -v -S -to 5 -aet "${MY_AE}" -aec "${qae}" \
        127.0.0.1 "${qport}" -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID 2>&1 | tr -d '\0') || rc_all=$?
    cnt_all=$(count_find_responses "${out_all}")
    local all_rsp
    all_rsp=$(sed -n '/Find Response:/,$p' <<<"${out_all}")
    if [ "${rc_all}" -eq 0 ] \
       && grep -Eq '(Final Find Response|Find Response:).*\(Success\)' <<<"${out_all}" \
       && [ "${cnt_all}" -eq 2 ] \
       && grep -Fq "${NS_ROOT}.15.2" <<<"${all_rsp}" \
       && grep -Fq "${NS_ROOT}.15.3" <<<"${all_rsp}" \
       && ! grep -Fq "${NS_ROOT}.15.1" <<<"${all_rsp}"; then
        record_pass "Case 15a MaxStudies=2: retained exact 2 newest studies (15.2, 15.3)"
    else
        record_fail "Case 15a MaxStudies=2: unexpected retained studies (rc=${rc_all}, count=${cnt_all})"
    fi

    # 15b: Oversized instance (128x128 16-bit CT > 16kb) refused with OutOfResources (0xA700)
    perl -e '
        use strict; use warnings;
        open my $fh, ">:raw", $ARGV[0] or die $!;
        print {$fh} (pack("v", 1024) x (128 * 128));
        close $fh or die $!;
    ' "${d}/big.bin"
    local big_study="${NS_ROOT}.15.4" big_series="${NS_ROOT}.15.4.1" big_sop="${NS_ROOT}.15.4.1.1"
    write_base_dump "${d}/big.dump" "1.2.840.10008.5.1.4.1.1.2" "${big_sop}" \
        "${big_study}" "${big_series}" "QUOTA_BIG" "QUOTA^OVERSIZED" "CT" \
        "Quota Oversized Study" "Oversized CT"
    cat >>"${d}/big.dump" <<EOF
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0010) US 128
(0028,0011) US 128
(0028,0100) US 16
(0028,0101) US 12
(0028,0102) US 11
(0028,0103) US 0
(7fe0,0010) OW =${d}/big.bin
EOF
    build_and_validate_dcm "Case 15b Oversized CT" "${d}/big.dump" "${d}/big.dcm" || {
        kill "${QUOTA_SCP_PID}" 2>/dev/null || true
        wait "${QUOTA_SCP_PID}" 2>/dev/null || true
        QUOTA_SCP_PID=""
        return 1
    }

    local big_rc=0
    timeout 20 storescu -d -to 5 -aet "${MY_AE}" -aec "${qae}" \
        127.0.0.1 "${qport}" "${d}/big.dcm" >"${d}/big_store.log" 2>&1 || big_rc=$?
    if [ "${big_rc}" -ne 0 ] \
       && ! grep -Eq 'DIMSE Status[[:space:]]*: 0x0000: Success' "${d}/big_store.log" \
       && grep -qiE '0xa700|OutOfResources|Refused' "${d}/big_store.log"; then
        record_pass "Case 15b MaxBytesPerStudy=16kb: oversized >16kb study refused with OutOfResources (rc=${big_rc})"
    else
        record_fail "Case 15b MaxBytesPerStudy=16kb: oversized study not refused cleanly (rc=${big_rc})"
        tail -n 15 "${d}/big_store.log" >&2 || true
    fi

    local out_post rc_post=0 cnt_post post_rsp
    out_post=$(timeout 20 findscu -v -S -to 5 -aet "${MY_AE}" -aec "${qae}" \
        127.0.0.1 "${qport}" -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID 2>&1 | tr -d '\0') || rc_post=$?
    cnt_post=$(count_find_responses "${out_post}")
    post_rsp=$(sed -n '/Find Response:/,$p' <<<"${out_post}")
    if [ "${rc_post}" -eq 0 ] \
       && [ "${cnt_post}" -eq 2 ] \
       && grep -Fq "${NS_ROOT}.15.2" <<<"${post_rsp}" \
       && grep -Fq "${NS_ROOT}.15.3" <<<"${post_rsp}" \
       && ! grep -Fq "${big_study}" <<<"${post_rsp}"; then
        record_pass "Case 15b MaxBytesPerStudy=16kb: existing studies 15.2 and 15.3 preserved after refusal"
    else
        record_fail "Case 15b MaxBytesPerStudy=16kb: existing studies altered after refusal (rc=${rc_post}, count=${cnt_post})"
    fi

    if timeout 5 echoscu -to 2 -aet "${MY_AE}" -aec "${qae}" 127.0.0.1 "${qport}" >/dev/null 2>&1; then
        record_pass "Case 15b Storage Quota: QUOTA_SCP remains healthy after quota refusal"
    else
        record_fail "Case 15b Storage Quota: QUOTA_SCP unhealthy after quota refusal"
    fi

    kill "${QUOTA_SCP_PID}" 2>/dev/null || true
    wait "${QUOTA_SCP_PID}" 2>/dev/null || true
    QUOTA_SCP_PID=""
}

run_case_rgb_sc
run_case_multiframe_us
run_case_basic_sr
run_case_utf8_charset
run_case_private_tags
run_case_small_pdu
run_case_unsupported_ts
run_case_duplicate_overwrite
run_case_encapsulated_pdf
run_case_uid_list_and_ranges
run_case_find_cancel
run_case_unknown_sop_and_burst
run_case_patient_root_get
run_case_invalid_qr_level
run_case_storage_quota_boundaries

print_summary "Protocol Coverage"
[ "${TEST_FAILED}" -eq 0 ]
