#!/bin/bash
set -euo pipefail

# Generate synthetic DICOM test data using dump2dcm.
# Usage: generate-test-data.sh [output_dir]
#
# Creates test patients with CT, MR, and CR modalities.
# Uses OID_ROOT env var for UID generation to avoid collision with clinical data.

OUTPUT_DIR="${1:-${TEST_DATA_DIR:-/dicom/testdata}}"
GENERATE_PIXEL_DATA="${GENERATE_PIXEL_DATA:-false}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source the fixture manifest (single source of truth for the OID root, UIDs,
# instance counts, and patient demographics). Installed to /usr/local/bin in
# the image; alongside in scripts/ for host runs. This also sets OID_ROOT.
if [ -f "${SCRIPT_DIR}/fixture-manifest.sh" ]; then
    # shellcheck source=scripts/fixture-manifest.sh
    source "${SCRIPT_DIR}/fixture-manifest.sh"
elif [ -f /usr/local/bin/fixture-manifest.sh ]; then
    # shellcheck source=/usr/local/bin/fixture-manifest.sh
    source /usr/local/bin/fixture-manifest.sh
else
    echo "[generate-test-data] ERROR: fixture-manifest.sh not found" >&2
    exit 1
fi

if [ -f "${SCRIPT_DIR}/pixel-data-profile.sh" ]; then
    # shellcheck source=scripts/pixel-data-profile.sh
    source "${SCRIPT_DIR}/pixel-data-profile.sh"
elif [ -f /usr/local/bin/pixel-data-profile.sh ]; then
    # shellcheck source=/usr/local/bin/pixel-data-profile.sh
    source /usr/local/bin/pixel-data-profile.sh
else
    echo "[generate-test-data] ERROR: pixel-data-profile.sh not found" >&2
    exit 1
fi

resolve_pixel_data_profile_defaults

# The legacy uniform PIXEL_DATA_ROWS / PIXEL_DATA_COLS introduced by PR #10
# would silently revert per-modality dimensions to a single shared value, so
# they are deprecated and ignored. Warn loudly if the operator still sets them.
if [ -n "${PIXEL_DATA_ROWS:-}" ] || [ -n "${PIXEL_DATA_COLS:-}" ]; then
    echo "[generate-test-data] WARNING: PIXEL_DATA_ROWS / PIXEL_DATA_COLS are deprecated and ignored." >&2
    echo "[generate-test-data]          Use {CT,MR,CR}_PIXEL_ROWS / _COLS or PIXEL_DATA_PROFILE instead." >&2
fi

# Reuse existing output only when it is this generator's own, complete output
# for the current settings (#138). Only ct/, mr/ and cr/ count, so a user's
# own DICOM files elsewhere under OUTPUT_DIR do not stop generation. Each
# folder must hold exact manifest instance counts, and every expected manifest
# file must be non-empty and carry the SOP Instance UID (OID_ROOT) and PixelData
# state (absent, or present with configured Rows and Columns) that the current
# settings produce. Otherwise a settings change or partial/corrupt output
# rewrites all managed folders cleanly.
file_matches_settings() {
    local path="$1" uid="$2" rows="$3" cols="$4" want have
    [ -s "${path}" ] || return 1
    want="(0008,0018) [${uid}]"
    if [ "${GENERATE_PIXEL_DATA}" = "true" ]; then
        want+=$'\n'"(0028,0010) ${rows}"$'\n'"(0028,0011) ${cols}"$'\n'"(7fe0,0010)"
    fi
    have=$(dcmdump -q +P 0008,0018 +P 0028,0010 +P 0028,0011 +P 7fe0,0010 \
               "${path}" 2>/dev/null \
           | awk '$1 == "(7fe0,0010)" { print $1; next } { print $1, $3 }') || return 1
    [ "${have}" = "${want}" ]
}

existing_output_is_current() {
    local mod count i
    for mod in ct mr cr; do
        case "${mod}" in
            ct) count="${MANIFEST_CT_COUNT}" ;;
            mr) count="${MANIFEST_MR_COUNT}" ;;
            cr) count="${MANIFEST_CR_COUNT}" ;;
        esac
        [ "$(find "${OUTPUT_DIR}/${mod}" -maxdepth 1 -type f -name '*.dcm' 2>/dev/null | wc -l)" -eq "${count}" ] || return 1
    done

    for i in $(seq 1 "${MANIFEST_CT_COUNT}"); do
        file_matches_settings "${OUTPUT_DIR}/ct/ct_pat001_${i}.dcm" \
            "${MANIFEST_CT_SERIES_UID}.${i}" "${CT_PIXEL_ROWS}" "${CT_PIXEL_COLS}" || return 1
    done
    for i in $(seq 1 "${MANIFEST_MR_T1_COUNT}"); do
        file_matches_settings "${OUTPUT_DIR}/mr/mr_pat002_s1_${i}.dcm" \
            "${MANIFEST_MR_T1_SERIES_UID}.${i}" "${MR_PIXEL_ROWS}" "${MR_PIXEL_COLS}" || return 1
    done
    for i in $(seq 1 "${MANIFEST_MR_T2_COUNT}"); do
        file_matches_settings "${OUTPUT_DIR}/mr/mr_pat002_s2_${i}.dcm" \
            "${MANIFEST_MR_T2_SERIES_UID}.${i}" "${MR_PIXEL_ROWS}" "${MR_PIXEL_COLS}" || return 1
    done
    for i in $(seq 1 "${MANIFEST_CR_COUNT}"); do
        file_matches_settings "${OUTPUT_DIR}/cr/cr_pat003_${i}.dcm" \
            "${MANIFEST_CR_SERIES_UID}.${i}" "${CR_PIXEL_ROWS}" "${CR_PIXEL_COLS}" || return 1
    done
}

if existing_output_is_current; then
    echo "[generate-test-data] Test data already exists in ${OUTPUT_DIR} for the current settings, skipping."
    exit 0
fi
if [ -n "$(find "${OUTPUT_DIR}/ct" "${OUTPUT_DIR}/mr" "${OUTPUT_DIR}/cr" -name '*.dcm' -print -quit 2>/dev/null)" ]; then
    echo "[generate-test-data] Existing test data in ${OUTPUT_DIR} is incomplete or was made with other settings; writing it again."
fi

mkdir -p "${OUTPUT_DIR}/ct" "${OUTPUT_DIR}/mr" "${OUTPUT_DIR}/cr"
find "${OUTPUT_DIR}/ct" "${OUTPUT_DIR}/mr" "${OUTPUT_DIR}/cr" -maxdepth 1 -name '*.dcm' -delete 2>/dev/null || true

echo "[generate-test-data] Generating synthetic DICOM files..."
echo "[generate-test-data] OID root: ${OID_ROOT}"
echo "[generate-test-data] Output: ${OUTPUT_DIR}"
if [ "${GENERATE_PIXEL_DATA}" = "true" ]; then
    echo "[generate-test-data] PixelData: profile=${PIXEL_DATA_PROFILE}, CT ${CT_PIXEL_ROWS}x${CT_PIXEL_COLS}, MR ${MR_PIXEL_ROWS}x${MR_PIXEL_COLS}, CR ${CR_PIXEL_ROWS}x${CR_PIXEL_COLS}"
else
    echo "[generate-test-data] PixelData: disabled (set GENERATE_PIXEL_DATA=true to enable)"
fi

GEN_TMPDIR=$(mktemp -d)
trap 'rm -rf "${GEN_TMPDIR}"' EXIT

# ── Helper: write a deterministic 16-bit MONOCHROME2 pixel buffer ─────
# Uses perl-base (present in debian:trixie-slim) for fast binary pack() output
# while keeping bit-identical pixel buffers across conservative and realistic
# dimensions (#143).
# Output: little-endian uint16 raw bytes, total = rows * cols * 2.
# Args: rows cols outfile
generate_pixel_data_file() {
    local rows="$1"
    local cols="$2"
    local outfile="$3"

    perl - "${rows}" "${cols}" "${outfile}" <<'PERL'
use strict;
use warnings;
my ($rows, $cols, $out) = @ARGV;
my @row = map { $cols > 1 ? int($_ * 65535 / ($cols - 1)) : 0 } (0 .. $cols - 1);
my $bytes = pack('v*', @row);
open my $fh, '>:raw', $out or die "open $out: $!";
print {$fh} ($bytes x $rows);
close $fh or die "close $out: $!";
PERL
}

# Shared 1D column-banded 16-bit little-endian buffer writer.
# Args: rows cols outfile value1 [value2 ...]
write_1d_banded_u16_le() {
    local rows="$1" cols="$2" outfile="$3"
    shift 3
    perl - "${rows}" "${cols}" "${outfile}" "$@" <<'PERL'
use strict;
use warnings;
my ($rows, $cols, $out, @vals) = @ARGV;
my @u16 = map { $_ & 0xFFFF } @vals;
my $n = scalar(@u16);
my @row = map {
    my $b = int($_ * $n / $cols);
    $b = $#u16 if $b > $#u16;
    $u16[$b];
} (0 .. $cols - 1);
my $bytes = pack('v*', @row);
open my $fh, '>:raw', $out or die "open $out: $!";
print {$fh} ($bytes x $rows);
close $fh or die "close $out: $!";
PERL
}

# ── CT 7-band signed Hounsfield Unit pattern ────────
# Vertical bands of HU values from air to bone. Two's-complement int16 encoding.
# Pattern: air(-1000) -> fat(-100) -> soft(40) -> muscle(60) -> liver(100)
#          -> contrast(600) -> bone(1000). The stored values are the HU values
# themselves (identity Rescale, see below).
generate_ct_buffer() {
    write_1d_banded_u16_le "$1" "$2" "$3" -1000 -100 40 60 100 600 1000
}

# ── MR 4-band intensity pattern (12-bit unsigned) ────
# CSF(256) -> gray-matter(1024) -> white-matter(2400) -> fat(3800).
generate_mr_buffer() {
    write_1d_banded_u16_le "$1" "$2" "$3" 256 1024 2400 3800
}

# ── CR chest-silhouette pattern (14-bit unsigned, 2D) ─
# Background ellipse silhouette with two narrow lung-field stripes and a
# central spine stripe (perl integer math keeps exact Bash integer parity).
generate_cr_buffer() {
    local rows="$1" cols="$2" outfile="$3"
    perl - "${rows}" "${cols}" "${outfile}" <<'PERL'
use strict;
use warnings;
use integer;
my ($rows, $cols, $out) = @ARGV;
my ($h_bg, $h_thorax, $h_lung, $h_spine) = map { pack('v', $_) } (500, 8000, 1500, 15000);
my $cx = $cols / 2;
my $cy = $rows / 2;
my $rx = ($cols * 2) / 5; $rx = 1 if $rx < 1;
my $ry = ($rows * 9) / 20; $ry = 1 if $ry < 1;
my $rx_sq = $rx * $rx;
my $ry_sq = $ry * $ry;
my $lung_l = ($cols * 30) / 100;
my $lung_r = ($cols * 70) / 100;
my $lung_hw = $cols / 50; $lung_hw = 1 if $lung_hw < 1;
my $spine_hw = $cols / 100; $spine_hw = 1 if $spine_hw < 1;

open my $fh, '>:raw', $out or die "open $out: $!";
for my $y (0 .. $rows - 1) {
    my $dy = $y - $cy;
    my $dy_sq = $dy * $dy;
    my $term = ($dy_sq >= $ry_sq) ? -1 : ($rx_sq - ($dy_sq * $rx_sq) / $ry_sq);
    my $row = '';
    for my $x (0 .. $cols - 1) {
        if ($x >= $cx - $spine_hw && $x <= $cx + $spine_hw) {
            $row .= $h_spine;
        } elsif ($term >= 0 && (($x - $cx) * ($x - $cx)) <= $term) {
            if (($x >= $lung_l - $lung_hw && $x <= $lung_l + $lung_hw) ||
                ($x >= $lung_r - $lung_hw && $x <= $lung_r + $lung_hw)) {
                $row .= $h_lung;
            } else {
                $row .= $h_thorax;
            }
        } else {
            $row .= $h_bg;
        }
    }
    print {$fh} $row;
}
close $fh or die "close $out: $!";
PERL
}

# ── Helper: create a DICOM file from attributes ─────
# Args: output_file sop_class_uid sop_instance_uid patient_name patient_id
#       patient_sex study_uid study_date accession modality study_id study_desc
#       series_uid series_number series_desc instance_number
create_dicom() {
    local output_file="$1"
    local sop_class_uid="$2"
    local sop_instance_uid="$3"
    local patient_name="$4"
    local patient_id="$5"
    local patient_sex="$6"
    local study_uid="$7"
    local study_date="$8"
    local accession="$9"
    local modality="${10}"
    local study_id="${11}"
    local study_desc="${12}"
    local series_uid="${13}"
    local series_number="${14}"
    local series_desc="${15}"
    local instance_number="${16}"

    local dump_file
    dump_file="${GEN_TMPDIR}/$(basename "${output_file}" .dcm).txt"

    cat > "${dump_file}" << DUMP
# DICOM dump file - generated by generate-test-data.sh

# File Meta Information
(0002,0001) OB 00\\01
(0002,0002) UI =${sop_class_uid}
(0002,0003) UI [${sop_instance_uid}]
(0002,0010) UI =LittleEndianExplicit

# Patient Module
(0010,0010) PN [${patient_name}]
(0010,0020) LO [${patient_id}]
(0010,0040) CS [${patient_sex}]

# General Study Module
(0008,0020) DA [${study_date}]
(0008,0030) TM [120000]
(0008,0050) SH [${accession}]
(0008,1030) LO [${study_desc}]
(0020,000D) UI [${study_uid}]
(0020,0010) SH [${study_id}]

# General Series Module
(0008,0060) CS [${modality}]
(0008,103E) LO [${series_desc}]
(0020,000E) UI [${series_uid}]
(0020,0011) IS [${series_number}]

# General Image Module
(0020,0013) IS [${instance_number}]

# SOP Common Module
(0008,0016) UI =${sop_class_uid}
(0008,0018) UI [${sop_instance_uid}]
DUMP

    if [ "${GENERATE_PIXEL_DATA}" = "true" ]; then
        # Resolve per-modality dimensions, attribute values, and the buffer
        # generator from the profile/override matrix configured at script start.
        # The PIXEL_EXPECTED table in tests/test-pixeldata.sh is the single
        # source of truth that mirrors these per-modality values.
        local mod_lc="${modality,,}"
        local rows cols bits_stored high_bit pix_rep extras
        case "${mod_lc}" in
            ct)
                rows="${CT_PIXEL_ROWS}"; cols="${CT_PIXEL_COLS}"
                bits_stored=16; high_bit=15; pix_rep=1
                # CT (PS3.3 C.8.2.1): Rescale tags map stored values to HU,
                # plus a soft-tissue display window (W/L 400/40). The buffer
                # already holds signed HU, so the Rescale is the identity
                # (slope 1, intercept 0); an intercept of -1024 would display
                # every band 1024 HU too low (#137).
                extras=$'\n(0028,1052) DS [0]\n(0028,1053) DS [1.0]\n(0028,1054) LO [HU]\n(0028,1050) DS [40]\n(0028,1051) DS [400]'
                ;;
            mr)
                rows="${MR_PIXEL_ROWS}"; cols="${MR_PIXEL_COLS}"
                bits_stored=12; high_bit=11; pix_rep=0
                # MR (PS3.3 C.8.3.1): intensity-based window, no Rescale tags.
                extras=$'\n(0028,1050) DS [2048]\n(0028,1051) DS [4096]'
                ;;
            cr)
                rows="${CR_PIXEL_ROWS}"; cols="${CR_PIXEL_COLS}"
                bits_stored=14; high_bit=13; pix_rep=0
                # CR (PS3.3 C.8.1.2): wide window plus identity presentation LUT.
                extras=$'\n(0028,1050) DS [8192]\n(0028,1051) DS [16383]\n(2050,0020) CS [IDENTITY]'
                ;;
            *)
                # Unknown modality: fall back to the legacy uniform 16-bit
                # unsigned gradient, sized to CT defaults.
                rows="${CT_PIXEL_ROWS}"; cols="${CT_PIXEL_COLS}"
                bits_stored=16; high_bit=15; pix_rep=0; extras=""
                ;;
        esac

        # Per-modality cache key prevents cross-modality buffer collisions.
        local pixel_file="${GEN_TMPDIR}/pixels_${mod_lc}_${rows}x${cols}.bin"
        if [ ! -s "${pixel_file}" ]; then
            case "${mod_lc}" in
                ct) generate_ct_buffer "${rows}" "${cols}" "${pixel_file}" ;;
                mr) generate_mr_buffer "${rows}" "${cols}" "${pixel_file}" ;;
                cr) generate_cr_buffer "${rows}" "${cols}" "${pixel_file}" ;;
                *)  generate_pixel_data_file "${rows}" "${cols}" "${pixel_file}" ;;
            esac
        fi

        cat >> "${dump_file}" << PIXDUMP

# Image Pixel Module
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0010) US ${rows}
(0028,0011) US ${cols}
(0028,0100) US 16
(0028,0101) US ${bits_stored}
(0028,0102) US ${high_bit}
(0028,0103) US ${pix_rep}${extras}
(7FE0,0010) OW =${pixel_file}
PIXDUMP
    fi

    dump2dcm "${dump_file}" "${output_file}"
}

# ── Patient 1: CT ───────────────────────────────────
echo "[generate-test-data] Creating Patient 1: ${MANIFEST_CT_PATIENT_NAME} (${MANIFEST_CT_MODALITY}, ${MANIFEST_CT_COUNT} instances)"

STUDY_UID="${MANIFEST_CT_STUDY_UID}"
SERIES_UID="${MANIFEST_CT_SERIES_UID}"

for i in $(seq 1 "${MANIFEST_CT_COUNT}"); do
    SOP_UID="${SERIES_UID}.${i}"
    create_dicom \
        "${OUTPUT_DIR}/ct/ct_pat001_${i}.dcm" \
        "CTImageStorage" \
        "${SOP_UID}" \
        "${MANIFEST_CT_PATIENT_NAME}" \
        "${MANIFEST_CT_PATIENT_ID}" \
        "${MANIFEST_CT_PATIENT_SEX}" \
        "${STUDY_UID}" \
        "${MANIFEST_CT_STUDY_DATE}" \
        "${MANIFEST_CT_ACCESSION}" \
        "${MANIFEST_CT_MODALITY}" \
        "${MANIFEST_CT_STUDY_ID}" \
        "${MANIFEST_CT_STUDY_DESC}" \
        "${SERIES_UID}" \
        "1" \
        "${MANIFEST_CT_SERIES_DESC}" \
        "${i}"
done

# ── Patient 2: MR (T1 + T2 series) ──────────────────
echo "[generate-test-data] Creating Patient 2: ${MANIFEST_MR_PATIENT_NAME} (${MANIFEST_MR_MODALITY}, ${MANIFEST_MR_COUNT} instances)"

STUDY_UID="${MANIFEST_MR_STUDY_UID}"

# Series 1: T1
SERIES_UID="${MANIFEST_MR_T1_SERIES_UID}"
for i in $(seq 1 "${MANIFEST_MR_T1_COUNT}"); do
    SOP_UID="${SERIES_UID}.${i}"
    create_dicom \
        "${OUTPUT_DIR}/mr/mr_pat002_s1_${i}.dcm" \
        "MRImageStorage" \
        "${SOP_UID}" \
        "${MANIFEST_MR_PATIENT_NAME}" \
        "${MANIFEST_MR_PATIENT_ID}" \
        "${MANIFEST_MR_PATIENT_SEX}" \
        "${STUDY_UID}" \
        "${MANIFEST_MR_STUDY_DATE}" \
        "${MANIFEST_MR_ACCESSION}" \
        "${MANIFEST_MR_MODALITY}" \
        "${MANIFEST_MR_STUDY_ID}" \
        "${MANIFEST_MR_STUDY_DESC}" \
        "${SERIES_UID}" \
        "1" \
        "${MANIFEST_MR_T1_SERIES_DESC}" \
        "${i}"
done

# Series 2: T2
SERIES_UID="${MANIFEST_MR_T2_SERIES_UID}"
for i in $(seq 1 "${MANIFEST_MR_T2_COUNT}"); do
    SOP_UID="${SERIES_UID}.${i}"
    create_dicom \
        "${OUTPUT_DIR}/mr/mr_pat002_s2_${i}.dcm" \
        "MRImageStorage" \
        "${SOP_UID}" \
        "${MANIFEST_MR_PATIENT_NAME}" \
        "${MANIFEST_MR_PATIENT_ID}" \
        "${MANIFEST_MR_PATIENT_SEX}" \
        "${STUDY_UID}" \
        "${MANIFEST_MR_STUDY_DATE}" \
        "${MANIFEST_MR_ACCESSION}" \
        "${MANIFEST_MR_MODALITY}" \
        "${MANIFEST_MR_STUDY_ID}" \
        "${MANIFEST_MR_STUDY_DESC}" \
        "${SERIES_UID}" \
        "2" \
        "${MANIFEST_MR_T2_SERIES_DESC}" \
        "${i}"
done

# ── Patient 3: CR ───────────────────────────────────
echo "[generate-test-data] Creating Patient 3: ${MANIFEST_CR_PATIENT_NAME} (${MANIFEST_CR_MODALITY}, ${MANIFEST_CR_COUNT} instances)"

STUDY_UID="${MANIFEST_CR_STUDY_UID}"
SERIES_UID="${MANIFEST_CR_SERIES_UID}"

for i in $(seq 1 "${MANIFEST_CR_COUNT}"); do
    SOP_UID="${SERIES_UID}.${i}"
    create_dicom \
        "${OUTPUT_DIR}/cr/cr_pat003_${i}.dcm" \
        "ComputedRadiographyImageStorage" \
        "${SOP_UID}" \
        "${MANIFEST_CR_PATIENT_NAME}" \
        "${MANIFEST_CR_PATIENT_ID}" \
        "${MANIFEST_CR_PATIENT_SEX}" \
        "${STUDY_UID}" \
        "${MANIFEST_CR_STUDY_DATE}" \
        "${MANIFEST_CR_ACCESSION}" \
        "${MANIFEST_CR_MODALITY}" \
        "${MANIFEST_CR_STUDY_ID}" \
        "${MANIFEST_CR_STUDY_DESC}" \
        "${SERIES_UID}" \
        "1" \
        "${MANIFEST_CR_SERIES_DESC}" \
        "${i}"
done

# ── Summary ──────────────────────────────────────────
if [ "$(id -u)" -eq 0 ] \
   && [[ "${HOST_UID:-}" =~ ^[0-9]+$ ]] \
   && [[ "${HOST_GID:-}" =~ ^[0-9]+$ ]]; then
    chown -R "${HOST_UID}:${HOST_GID}" "${OUTPUT_DIR}/ct" "${OUTPUT_DIR}/mr" "${OUTPUT_DIR}/cr"
fi

TOTAL=$(find "${OUTPUT_DIR}/ct" "${OUTPUT_DIR}/mr" "${OUTPUT_DIR}/cr" -name "*.dcm" | wc -l)
echo "[generate-test-data] Generation complete: ${TOTAL} DICOM files"
echo "[generate-test-data] CT: $(find "${OUTPUT_DIR}/ct" -name "*.dcm" | wc -l) files"
echo "[generate-test-data] MR: $(find "${OUTPUT_DIR}/mr" -name "*.dcm" | wc -l) files"
echo "[generate-test-data] CR: $(find "${OUTPUT_DIR}/cr" -name "*.dcm" | wc -l) files"
