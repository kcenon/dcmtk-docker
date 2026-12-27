#!/bin/bash
# Shared PACS storage sweep, quarantine, and index.dat reconciliation helpers.
# Sourced by scripts/entrypoint.sh and unit tests.

if ! declare -F log_info >/dev/null 2>&1; then
    log_info()  { echo "[storage-recovery] INFO:  $*"; }
fi
if ! declare -F log_warn >/dev/null 2>&1; then
    log_warn()  { echo "[storage-recovery] WARN:  $*" >&2; }
fi
if ! declare -F log_error >/dev/null 2>&1; then
    log_error() { echo "[storage-recovery] ERROR: $*" >&2; }
fi

quarantine_corrupt_dcm() {
    local ae_dir="${1%/}"
    local file="$2"
    local reason="$3"
    local corrupt_dir="${ae_dir}/.corrupt"
    mkdir -p "${corrupt_dir}"
    local base_name dest n=1 ts
    base_name=$(basename "${file}")
    dest="${corrupt_dir}/${base_name}.corrupt"
    if [ -e "${dest}" ]; then
        ts=$(date +%s)
        while :; do
            dest="${corrupt_dir}/${base_name}.${ts}.${n}.corrupt"
            [ ! -e "${dest}" ] && break
            n=$((n + 1))
        done
    fi
    mv -- "${file}" "${dest}"
    case "${file}" in
        "${ae_dir}/seed/"*) PACS_SEED_DAMAGED=1 ;;
    esac
    log_warn "Quarantined corrupt DICOM file (${reason}): ${file} -> ${dest}"
}

sweep_pacs_storage() {
    local ae_dir="${1%/}"
    PACS_ORPHANS_REMOVED=0
    PACS_QUARANTINED_COUNT=0
    PACS_SEED_DAMAGED=0
    [ -d "${ae_dir}" ] || return 0

    local kind path
    while IFS=$'\t' read -r -d '' kind path; do
        case "${kind}" in
            ORPHAN)
                PACS_ORPHANS_REMOVED=$((PACS_ORPHANS_REMOVED + 1))
                case "${path}" in
                    "${ae_dir}/seed/"*) PACS_SEED_DAMAGED=1 ;;
                esac
                ;;
            BAD_HEADER)
                quarantine_corrupt_dcm "${ae_dir}" "${path}" "invalid Part 10 header"
                PACS_QUARANTINED_COUNT=$((PACS_QUARANTINED_COUNT + 1))
                ;;
        esac
    done < <(perl -e '
        use strict;
        use warnings;
        my ($root) = @ARGV;
        sub scan_dir {
            my ($dir) = @_;
            opendir my $dh, $dir or return;
            my @entries = sort readdir $dh;
            closedir $dh;
            for my $name (@entries) {
                next if $name eq "." || $name eq ".." || $name eq ".corrupt";
                my $p = "$dir/$name";
                if (-l $p) {
                    next;
                } elsif (-d _) {
                    scan_dir($p);
                    next;
                }
                next unless $name =~ /\.dcm\z/ && -f _;
                my $sz = -s _;
                if (!defined $sz || $sz == 0) {
                    if (unlink $p) {
                        print "ORPHAN\t$p\0";
                    }
                    next;
                }
                my $buf = "";
                if (open my $fh, "<:raw", $p) {
                    my $n = read($fh, $buf, 132);
                    close $fh;
                    if (!defined $n || $n < 132 || substr($buf, 128, 4) ne "DICM") {
                        print "BAD_HEADER\t$p\0";
                    }
                } else {
                    print "BAD_HEADER\t$p\0";
                }
            }
        }
        scan_dir($root);
    ' "${ae_dir}")

    if [ "${PACS_ORPHANS_REMOVED}" -gt 0 ]; then
        log_warn "Removed ${PACS_ORPHANS_REMOVED} zero-byte crash-orphan .dcm file(s) from ${ae_dir}"
    fi
}

rebuild_pacs_index() {
    local ae_dir="${1%/}"
    local reason="$2"
    local seed_damaged="${PACS_SEED_DAMAGED:-0}"
    local seed_gen="${PACS_SEED_GENERATOR:-/usr/local/bin/generate-test-data.sh}"
    log_warn "Rebuilding PACS index.dat in ${ae_dir} (${reason})..."
    rm -f "${ae_dir}/index.dat"

    local stored_dcm
    while IFS= read -r -d '' stored_dcm; do
        if ! dcmdump -q "${stored_dcm}" >/dev/null 2>&1; then
            quarantine_corrupt_dcm "${ae_dir}" "${stored_dcm}" "failed dcmdump"
            case "${stored_dcm}" in
                "${ae_dir}/seed/"*) seed_damaged=1 ;;
            esac
        fi
    done < <(find "${ae_dir}" -not -path "${ae_dir}/.corrupt/*" -type f -name '*.dcm' -print0 2>/dev/null || true)

    if [ "${seed_damaged}" -ne 0 ] && [ "${GENERATE_TEST_DATA:-false}" = "true" ] && [ -x "${seed_gen}" ]; then
        log_warn "Self-healing damaged seed directory ${ae_dir}/seed before indexing..."
        "${seed_gen}" "${ae_dir}/seed" || return 1
        PACS_SEED_DAMAGED=0
    fi

    local -a all_files=()
    local f
    if [ -d "${ae_dir}/seed" ]; then
        while IFS= read -r -d '' f; do
            all_files+=("${f}")
        done < <(find "${ae_dir}/seed" -type f -name '*.dcm' -print0 2>/dev/null || true)
    fi
    while IFS= read -r -d '' f; do
        all_files+=("${f}")
    done < <(find "${ae_dir}" -not -path "${ae_dir}/.corrupt/*" -not -path "${ae_dir}/seed/*" -type f -name '*.dcm' -print0 2>/dev/null || true)

    local healthy_count="${#all_files[@]}"
    if [ "${healthy_count}" -eq 0 ]; then
        log_info "No healthy DICOM files to index in ${ae_dir}; leaving archive empty."
        return 0
    fi

    local err_file
    err_file=$(mktemp)
    if dcmqridx "${ae_dir}" "${all_files[@]}" >"${err_file}" 2>&1; then
        rm -f "${err_file}"
        log_info "Index rebuild complete (${healthy_count} files registered)."
        return 0
    fi

    log_error "dcmqridx failed while indexing ${ae_dir}:"
    cat "${err_file}" >&2 || true
    rm -f "${err_file}"
    return 1
}

reconcile_pacs_index() {
    local ae_dir="${1%/}"
    local disk_list idx_list disk_count idx_out idx_rc rc=0

    disk_list=$(mktemp)
    idx_list=$(mktemp)

    find "${ae_dir}" -not -path "${ae_dir}/.corrupt/*" -type f -name '*.dcm' 2>/dev/null \
        | tr -s '/' | LC_ALL=C sort -u > "${disk_list}" || true
    disk_count=$(wc -l < "${disk_list}" | tr -d ' ')

    if [ "${PACS_QUARANTINED_COUNT:-0}" -gt 0 ] || [ "${PACS_SEED_DAMAGED:-0}" -ne 0 ]; then
        rm -f "${disk_list}" "${idx_list}"
        rebuild_pacs_index "${ae_dir}" "quarantined ${PACS_QUARANTINED_COUNT:-0} corrupt DICOM file(s)"
        return $?
    fi

    if [ "${disk_count}" -eq 0 ]; then
        if [ -e "${ae_dir}/index.dat" ]; then
            idx_rc=0
            idx_out=$(LC_ALL=C dcmqridx -p "${ae_dir}" 2>&1 | tr -d '\0') || idx_rc=$?
            if [ "${idx_rc}" -ne 0 ] \
               || ! grep -q 'RECORDS IN THIS INDEXFILE:' <<<"${idx_out}" \
               || grep -q '^[[:space:]]*Filename:[[:space:]]*' <<<"${idx_out}"; then
                rm -f "${disk_list}" "${idx_list}"
                rebuild_pacs_index "${ae_dir}" "stale or corrupt index.dat in empty archive"
                return $?
            fi
        fi
        rm -f "${disk_list}" "${idx_list}"
        return 0
    fi

    if [ ! -s "${ae_dir}/index.dat" ]; then
        rm -f "${disk_list}" "${idx_list}"
        rebuild_pacs_index "${ae_dir}" "missing or zero-byte index.dat with ${disk_count} DICOM file(s) on disk"
        return $?
    fi

    idx_rc=0
    idx_out=$(LC_ALL=C dcmqridx -p "${ae_dir}" 2>&1 | tr -d '\0') || idx_rc=$?
    if [ "${idx_rc}" -ne 0 ] || ! grep -q 'RECORDS IN THIS INDEXFILE:' <<<"${idx_out}"; then
        rm -f "${disk_list}" "${idx_list}"
        rebuild_pacs_index "${ae_dir}" "corrupt index.dat failed dcmqridx -p"
        return $?
    fi

    sed -n 's/^[[:space:]]*Filename:[[:space:]]*//p' <<<"${idx_out}" \
        | sed 's/[[:space:]]*$//' \
        | tr -s '/' \
        | LC_ALL=C sort -u > "${idx_list}" || true

    if ! cmp -s "${disk_list}" "${idx_list}"; then
        rm -f "${disk_list}" "${idx_list}"
        rebuild_pacs_index "${ae_dir}" "index.dat out of sync with ${disk_count} DICOM file(s) on disk"
        return $?
    fi

    rm -f "${disk_list}" "${idx_list}"
    log_info "Index verified (${disk_count} records in ${ae_dir}/index.dat)"
    return "${rc}"
}
