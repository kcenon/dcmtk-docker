#!/bin/bash
set -euo pipefail

# DCMTK PACS Test Environment - Entrypoint Script
# Dispatches to the appropriate service based on the ROLE environment variable.

# ── Defaults ─────────────────────────────────────────
ROLE="${ROLE:-pacs-server}"
AE_TITLE="${AE_TITLE:-DCMTK_PACS}"
DICOM_PORT="${DICOM_PORT:-11112}"
STORAGE_DIR="${STORAGE_DIR:-/dicom/db}"
LOG_LEVEL="${LOG_LEVEL:-info}"
GENERATE_TEST_DATA="${GENERATE_TEST_DATA:-false}"
TEST_DATA_DIR="${TEST_DATA_DIR:-/dicom/testdata}"
CONFIG_TEMPLATE="${CONFIG_TEMPLATE:-/etc/dcmtk/dcmqrscp-primary.cfg.template}"

# Map LOG_LEVEL to DCMTK --log-level values
map_log_level() {
    case "${LOG_LEVEL}" in
        debug) echo "debug" ;;
        info)  echo "info"  ;;
        warn)  echo "warn"  ;;
        error) echo "error" ;;
        *)     echo "info"  ;;
    esac
}

DCMTK_LOG_LEVEL=$(map_log_level)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Logging helpers ──────────────────────────────────
log_info()  { echo "[entrypoint] INFO:  $*"; }
log_warn()  { echo "[entrypoint] WARN:  $*" >&2; }
log_error() { echo "[entrypoint] ERROR: $*" >&2; }

if [ -f "${SCRIPT_DIR}/pacs-storage-recovery.sh" ]; then
    # shellcheck source=scripts/pacs-storage-recovery.sh
    source "${SCRIPT_DIR}/pacs-storage-recovery.sh"
elif [ -f /usr/local/bin/pacs-storage-recovery.sh ]; then
    # shellcheck disable=SC1091
    source /usr/local/bin/pacs-storage-recovery.sh
else
    log_error "pacs-storage-recovery.sh not found"
    exit 1
fi

# Explicit presets keep command arguments separate and preserve the default.
INCOMING_TS=()
OUTGOING_TS=()
configure_transfer_syntax() {
    case "${DICOM_TRANSFER_SYNTAX:-uncompressed}" in
        uncompressed) ;;
        jpeg-lossless)    INCOMING_TS=(+xs) ;;
        jpeg-ls-lossless) INCOMING_TS=(+xt) ;;
        rle-lossless)     INCOMING_TS=(+xr) ;;
        *) log_error "Invalid DICOM_TRANSFER_SYNTAX: ${DICOM_TRANSFER_SYNTAX}"; exit 1 ;;
    esac
    case "${DICOM_MOVE_TRANSFER_SYNTAX:-uncompressed}" in
        uncompressed) ;;
        jpeg-lossless)    OUTGOING_TS=(-xs) ;;
        jpeg-ls-lossless) OUTGOING_TS=(-xt) ;;
        rle-lossless)     OUTGOING_TS=(-xr) ;;
        *) log_error "Invalid DICOM_MOVE_TRANSFER_SYNTAX: ${DICOM_MOVE_TRANSFER_SYNTAX}"; exit 1 ;;
    esac

}

# ── Generate test data ───────────────────────────────
maybe_generate_test_data() {
    if [ "${GENERATE_TEST_DATA}" = "true" ]; then
        if [ -x /usr/local/bin/generate-test-data.sh ]; then
            log_info "Generating synthetic test data..."
            /usr/local/bin/generate-test-data.sh "${TEST_DATA_DIR}"
        else
            log_info "generate-test-data.sh not found, skipping test data generation"
        fi
    fi
}

compute_seed_signature() {
    (
        if [ -f "${SCRIPT_DIR}/pixel-data-profile.sh" ]; then
            # shellcheck source=scripts/pixel-data-profile.sh
            source "${SCRIPT_DIR}/pixel-data-profile.sh"
            resolve_pixel_data_profile_defaults >/dev/null
        elif [ -f /usr/local/bin/pixel-data-profile.sh ]; then
            # shellcheck disable=SC1091
            source /usr/local/bin/pixel-data-profile.sh
            resolve_pixel_data_profile_defaults >/dev/null
        fi
        printf '%s\n' \
            "${OID_ROOT:-1.2.826.0.1.3680043.8.499}" \
            "${GENERATE_PIXEL_DATA:-false}" \
            "${PIXEL_DATA_PROFILE:-conservative}" \
            "${CT_PIXEL_ROWS:-}" "${CT_PIXEL_COLS:-}" \
            "${MR_PIXEL_ROWS:-}" "${MR_PIXEL_COLS:-}" \
            "${CR_PIXEL_ROWS:-}" "${CR_PIXEL_COLS:-}" \
            | sha256sum | awk '{print "sig=" $1}'
    )
}

# ── Role: pacs-server (dcmqrscp) ────────────────────
start_pacs_server() {
    configure_transfer_syntax
    log_info "Starting PACS server: AE_TITLE=${AE_TITLE}, PORT=${DICOM_PORT}"

    local ae_dir="${STORAGE_DIR%/}/${AE_TITLE}"
    mkdir -p "${ae_dir}"

    # Single-pass O(1) sweep for 0-byte crash orphans and invalid Part 10 headers.
    sweep_pacs_storage "${ae_dir}"

    # Process config template with an explicit variable allowlist.
    if [ -f "${CONFIG_TEMPLATE}" ]; then
        log_info "Processing config template: ${CONFIG_TEMPLATE}"
        local allowed_vars
        allowed_vars='${DICOM_PORT} ${MAX_PDU_SIZE} ${MAX_ASSOCIATIONS} ${TEST_SCU_AE_TITLE} ${STORESCP_AE_TITLE} ${PACS1_AE_TITLE} ${PACS2_AE_TITLE} ${AE_TITLE} ${STORAGE_DIR} ${MAX_STUDIES} ${MAX_BYTES_PER_STUDY}'
        envsubst "${allowed_vars}" < "${CONFIG_TEMPLATE}" > /tmp/dcmqrscp.cfg
        chmod 0600 /tmp/dcmqrscp.cfg
        if grep -Eq '^[[:space:]]*[^#].*\$\{[A-Za-z_][A-Za-z0-9_]*\}' /tmp/dcmqrscp.cfg; then
            log_error "Unexpanded template placeholder in /tmp/dcmqrscp.cfg"
            exit 1
        fi
    else
        log_error "Config template not found: ${CONFIG_TEMPLATE}"
        exit 1
    fi

    # Inject ad-hoc C-MOVE destinations from EXTRA_PEERS (if any) into the
    # rendered HostTable, so retrieval to an external listener does not require
    # editing the template or rebuilding. See scripts/inject-extra-peers.sh.
    if [ -n "${EXTRA_PEERS:-}" ] && [ -x /usr/local/bin/inject-extra-peers.sh ]; then
        log_info "Injecting ad-hoc C-MOVE peers: ${EXTRA_PEERS}"
        EXTRA_PEERS_ALLOW_INBOUND="${EXTRA_PEERS_ALLOW_INBOUND:-false}" \
        EXTRA_PEERS_STRICT="${EXTRA_PEERS_STRICT:-true}" \
            /usr/local/bin/inject-extra-peers.sh /tmp/dcmqrscp.cfg
    fi

    # Security check: warn if rendered config uses 'ANY' Peers
    # (test default; not safe for production - see config/dcmqrscp-production.cfg.example)
    if grep -Eq '^[[:space:]]*[^#].*[[:space:]]ANY[[:space:]]*$' /tmp/dcmqrscp.cfg; then
        log_warn "dcmqrscp AETable uses 'ANY' Peers - any SCU may connect without AE Title verification."
        log_warn "This is TEST-ONLY. For production, see config/dcmqrscp-production.cfg.example."
    fi

    # Seed initial fixtures inside the persistent PACS volume (${STORAGE_DIR}) so
    # pacs-server keeps its root filesystem read-only (#143).
    #
    # Indexing is gated by "${ae_dir}/.indexed":
    # - A 0-byte marker created by `touch` (e.g. wipe-pacs-storage / clean_pacs_storage)
    #   intentionally keeps storage empty without re-seeding.
    # - A matching `sig=<sha256>` marker skips redundant regeneration/indexing across restarts.
    # - Missing or mismatched `sig=` regenerates seed fixtures and re-indexes them.
    local index_rebuilt=false
    if [ "${GENERATE_TEST_DATA}" = "true" ]; then
        local marker="${ae_dir}/.indexed"
        local seed_dir="${ae_dir}/seed"
        local sig="" current_sig=""
        sig=$(compute_seed_signature)
        if [ -f "$marker" ] && [ ! -s "$marker" ]; then
            log_info "Skipping seed indexing; empty marker present at ${marker} (host wipe)"
        else
            if [ -s "$marker" ]; then
                current_sig=$(cat "$marker" 2>/dev/null || true)
            fi
            local expected_seed_count=13 existing_seed_count=0
            if [ -f "${SCRIPT_DIR}/fixture-manifest.sh" ]; then
                expected_seed_count=$(
                    # shellcheck source=scripts/fixture-manifest.sh
                    source "${SCRIPT_DIR}/fixture-manifest.sh"
                    printf '%s' "${MANIFEST_TOTAL_COUNT:-13}"
                )
            elif [ -f /usr/local/bin/fixture-manifest.sh ]; then
                expected_seed_count=$(
                    # shellcheck disable=SC1091
                    source /usr/local/bin/fixture-manifest.sh
                    printf '%s' "${MANIFEST_TOTAL_COUNT:-13}"
                )
            fi
            if [ -d "${seed_dir}" ]; then
                existing_seed_count=$(find "${seed_dir}" -type f -name '*.dcm' 2>/dev/null | wc -l | tr -d ' ')
            fi
            if [ "${current_sig}" = "${sig}" ] \
               && [ "${PACS_SEED_DAMAGED:-0}" -eq 0 ] \
               && [ "${existing_seed_count}" -eq "${expected_seed_count}" ]; then
                log_info "Skipping seed regeneration; seed signature and count (${existing_seed_count}) match at ${marker}"
            elif [ ! -x /usr/local/bin/generate-test-data.sh ]; then
                log_info "generate-test-data.sh not found, skipping seed generation"
            else
                if [ "${current_sig}" = "${sig}" ]; then
                    log_warn "Seed directory damaged or incomplete (${existing_seed_count}/${expected_seed_count}); regenerating seed fixtures and index.dat..."
                    rm -rf "${seed_dir}"
                elif [ -n "${current_sig}" ]; then
                    log_info "Seed signature changed (${current_sig} -> ${sig}); rebuilding seed fixtures and index.dat..."
                    rm -rf "${seed_dir}"
                fi
                log_info "Generating synthetic seed fixtures into ${seed_dir}..."
                /usr/local/bin/generate-test-data.sh "${seed_dir}"
                local dcm_count
                dcm_count=$(find "${seed_dir}" -type f -name "*.dcm" 2>/dev/null | wc -l | tr -d ' ')
                if [ "$dcm_count" -eq 0 ]; then
                    log_error "Seed generator produced 0 DICOM files in ${seed_dir}"
                    exit 1
                fi
                log_info "Registering DICOM files with PACS database (${dcm_count} seed files)..."
                if rebuild_pacs_index "${ae_dir}" "seed registration (${dcm_count} seed files)"; then
                    local tmp_marker
                    tmp_marker=$(mktemp "${ae_dir}/.indexed.tmp.XXXXXX")
                    printf '%s\n' "${sig}" > "${tmp_marker}"
                    mv -f "${tmp_marker}" "$marker"
                    log_info "Indexing complete; marker signature written atomically to ${marker}"
                    index_rebuilt=true
                else
                    exit 1
                fi
            fi
        fi
    fi

    # Verify index.dat integrity and sync with disk on every startup path
    # (normal restarts, secondary PACS, or post-quarantine recovery).
    if [ "${index_rebuilt}" = false ]; then
        reconcile_pacs_index "${ae_dir}" || exit 1
    fi

    # TLS requires a dcmqrscp built with OpenSSL (DCMTK 3.6.9 or later).
    # Capture all help output before matching so pipefail cannot mistake a
    # writer's SIGPIPE for missing TLS support.
    if [ "${TLS_ENABLED:-false}" = "true" ]; then
        local qr_help
        qr_help=$(dcmqrscp --help 2>&1 || true)
        if [[ "$qr_help" == *--enable-tls* ]] && [[ "$qr_help" == *--require-peer-cert* ]]; then
            local cert_dir="${TLS_CERT_DIR:-/dicom/certs}"
            local client_cert_dir="${TLS_CLIENT_CERT_DIR:-${cert_dir}}"
            if [ -x /usr/local/bin/gen-certs.sh ]; then
                /usr/local/bin/gen-certs.sh "${cert_dir}" "${client_cert_dir}"
            fi
            log_info "Starting dcmqrscp with mTLS (-rc) on port ${DICOM_PORT}..."
            exec dcmqrscp --log-level "${DCMTK_LOG_LEVEL}" \
                "${INCOMING_TS[@]}" "${OUTGOING_TS[@]}" \
                +tls "${cert_dir}/server-key.pem" "${cert_dir}/server-cert.pem" \
                +cf "${cert_dir}/ca-cert.pem" -rc \
                -c /tmp/dcmqrscp.cfg "${DICOM_PORT}"
        else
            log_error "TLS_ENABLED=true, but this dcmqrscp lacks required TLS options (--enable-tls / --require-peer-cert)."
            log_error "Use DCMTK 3.6.9 or later built with OpenSSL, or unset TLS_ENABLED for cleartext."
            log_error "Refusing to start: a PACS asked to serve TLS must not silently fall back to plaintext."
            exit 1
        fi
    fi

    log_info "Starting dcmqrscp on port ${DICOM_PORT}..."
    exec dcmqrscp --log-level "${DCMTK_LOG_LEVEL}" \
                "${INCOMING_TS[@]}" "${OUTGOING_TS[@]}" \
        -c /tmp/dcmqrscp.cfg "${DICOM_PORT}"
}

# ── Role: storescp (C-STORE receiver) ────────────────
start_storescp() {
    configure_transfer_syntax
    log_info "Starting Store SCP: AE_TITLE=${AE_TITLE}, PORT=${DICOM_PORT}"

    umask 0002
    mkdir -p "${STORAGE_DIR}"
    chmod 2775 "${STORAGE_DIR}" 2>/dev/null || true

    if [ "${TLS_ENABLED:-false}" = "true" ]; then
        local scp_help
        scp_help=$(storescp --help 2>&1 || true)
        if [[ "$scp_help" == *--enable-tls* ]] && [[ "$scp_help" == *--require-peer-cert* ]]; then
            local cert_dir="${TLS_CERT_DIR:-/dicom/certs}"
            local client_cert_dir="${TLS_CLIENT_CERT_DIR:-${cert_dir}}"
            if [ -x /usr/local/bin/gen-certs.sh ]; then
                /usr/local/bin/gen-certs.sh "${cert_dir}" "${client_cert_dir}"
            fi
            log_info "Starting storescp with mTLS (-rc) on port ${DICOM_PORT}..."
            exec storescp --log-level "${DCMTK_LOG_LEVEL}" \
                "${INCOMING_TS[@]}" \
                +tls "${cert_dir}/server-key.pem" "${cert_dir}/server-cert.pem" \
                +cf "${cert_dir}/ca-cert.pem" -rc \
                --output-directory "${STORAGE_DIR}" \
                --aetitle "${AE_TITLE}" \
                --sort-on-study-uid prefix \
                --filename-extension .dcm \
                "${DICOM_PORT}"
        else
            log_error "TLS_ENABLED=true, but this storescp lacks required TLS options (--enable-tls / --require-peer-cert)."
            log_error "Use DCMTK 3.6.9 or later built with OpenSSL, or unset TLS_ENABLED for cleartext."
            log_error "Refusing to start: a receiver asked to serve TLS must not silently fall back to plaintext."
            exit 1
        fi
    fi

    log_info "Starting storescp on port ${DICOM_PORT}..."
    exec storescp --log-level "${DCMTK_LOG_LEVEL}" \
        "${INCOMING_TS[@]}" \
        --output-directory "${STORAGE_DIR}" \
        --aetitle "${AE_TITLE}" \
        --sort-on-study-uid prefix \
        --filename-extension .dcm \
        "${DICOM_PORT}"
}

# ── Role: test-client ────────────────────────────────
start_test_client() {
    # A restarted container must not reuse readiness from its previous run.
    rm -f /tmp/dcmtk-test-client.ready
    log_info "Starting test client: AE_TITLE=${AE_TITLE}"

    if [ "${GENERATE_TEST_DATA}" = "true" ] && [ ! -w "${TEST_DATA_DIR}" ]; then
        log_error "${TEST_DATA_DIR} is not writable by uid $(id -u). On Linux, start via './pacs.sh up' or set HOST_UID=\$(id -u) HOST_GID=\$(id -g)."
        exit 1
    fi

    # Generate test data if enabled
    maybe_generate_test_data

    touch /tmp/dcmtk-test-client.ready
    log_info "Test client ready. Available tools: echoscu, storescu, findscu, movescu, getscu"
    log_info "Container will stay alive. Use 'docker compose exec test-client <command>' to run tools."
    exec sleep infinity
}

# ── Role: worklist (wlmscpfs - Modality Worklist SCP) ─
start_worklist() {
    log_info "Starting Modality Worklist SCP: AE_TITLE=${AE_TITLE}, PORT=${DICOM_PORT}"

    local wlm_data_dir="${WLM_DATA_DIR:-/dicom/worklist}"
    mkdir -p "${wlm_data_dir}"

    # Generate manifest-driven worklist items (and the mandatory lockfile) unless
    # disabled. wlmscpfs serves items from <wlm_data_dir>/<CalledAETitle>/*.wl.
    if [ "${GENERATE_WORKLIST:-true}" = "true" ] && [ -x /usr/local/bin/generate-worklist.sh ]; then
        log_info "Generating worklist data..."
        /usr/local/bin/generate-worklist.sh "${wlm_data_dir}"
    fi

    log_info "Starting wlmscpfs on port ${DICOM_PORT} (data: ${wlm_data_dir})..."
    exec wlmscpfs --log-level "${DCMTK_LOG_LEVEL}" \
        -dfp "${wlm_data_dir}" \
        --disable-file-reject \
        "${DICOM_PORT}"
}

# ── Role: custom ─────────────────────────────────────
start_custom() {
    log_info "Custom mode: executing command: $*"
    exec "$@"
}

# ── Dispatch ─────────────────────────────────────────
log_info "Role: ${ROLE}"

case "${ROLE}" in
    pacs-server)
        start_pacs_server
        ;;
    storescp)
        start_storescp
        ;;
    test-client)
        start_test_client
        ;;
    worklist)
        start_worklist
        ;;
    custom)
        start_custom "$@"
        ;;
    *)
        log_error "Unknown role: ${ROLE}"
        log_error "Valid roles: pacs-server, storescp, test-client, worklist, custom"
        exit 1
        ;;
esac
