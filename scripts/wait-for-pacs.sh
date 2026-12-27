#!/bin/bash
set -euo pipefail

# Wait for a DICOM SCP to become reachable via C-ECHO.
# Usage: wait-for-pacs.sh [--no-tls] <host> <port> [ae_title] [max_retries] [interval]

NO_TLS=false
if [ "${1:-}" = "--no-tls" ]; then
    NO_TLS=true
    shift
fi

CALLING_AE="${AE_TITLE_SCU:-${AE_TITLE:-TEST_SCU}}"
HOST="${1:?Usage: wait-for-pacs.sh [--no-tls] <host> <port> [ae_title] [max_retries] [interval]}"
PORT="${2:?Usage: wait-for-pacs.sh [--no-tls] <host> <port> [ae_title] [max_retries] [interval]}"
TARGET_AE="${3:-ANY-SCP}"
MAX_RETRIES="${4:-30}"
INTERVAL="${5:-2}"

USE_TLS=false
if [ "${NO_TLS}" = false ] \
   && [ "${TLS_ENABLED:-false}" = "true" ] \
   && [ "${HOST}" != "mwl-server" ] \
   && [ "${TARGET_AE}" != "${WLM_AE_TITLE:-DCMTK_WLM}" ]; then
    USE_TLS=true
fi

echo "Waiting for PACS at ${HOST}:${PORT} (AE: ${TARGET_AE})..."

# Capture echoscu's stderr so a permanent misconfiguration (e.g. an AE Title
# the SCP refuses or missing TLS material) can be distinguished from transient
# non-readiness instead of being swallowed for the whole retry window.
ECHOSCU_ERR="$(mktemp)"
trap 'rm -f "${ECHOSCU_ERR}"' EXIT

for i in $(seq 1 "${MAX_RETRIES}"); do
    if [ "${USE_TLS}" = true ]; then
        CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"
        if [ ! -s "${CERT_DIR}/client-key.pem" ] \
           || [ ! -s "${CERT_DIR}/client-cert.pem" ] \
           || [ ! -s "${CERT_DIR}/ca-cert.pem" ]; then
            printf 'ERROR: TLS_ENABLED=true but client TLS material missing in %s\n' \
                "${CERT_DIR}" >"${ECHOSCU_ERR}"
            echo "  Attempt ${i}/${MAX_RETRIES} - waiting for client TLS material in ${CERT_DIR}, retrying in ${INTERVAL}s..."
            if [ "${i}" -lt "${MAX_RETRIES}" ]; then
                sleep "${INTERVAL}"
            fi
            continue
        fi
        if echoscu \
                +tls "${CERT_DIR}/client-key.pem" "${CERT_DIR}/client-cert.pem" \
                +cf "${CERT_DIR}/ca-cert.pem" -rc \
                -aet "${CALLING_AE}" -aec "${TARGET_AE}" \
                "${HOST}" "${PORT}" 2>"${ECHOSCU_ERR}"; then
            echo "PACS ${HOST}:${PORT} is ready (attempt ${i}/${MAX_RETRIES})"
            exit 0
        fi
    else
        if echoscu -aet "${CALLING_AE}" -aec "${TARGET_AE}" \
                "${HOST}" "${PORT}" 2>"${ECHOSCU_ERR}"; then
            echo "PACS ${HOST}:${PORT} is ready (attempt ${i}/${MAX_RETRIES})"
            exit 0
        fi
    fi
    echo "  Attempt ${i}/${MAX_RETRIES} - not ready, retrying in ${INTERVAL}s..."
    if [ "${i}" -lt "${MAX_RETRIES}" ]; then
        sleep "${INTERVAL}"
    fi
done

echo "ERROR: PACS ${HOST}:${PORT} not ready after $((MAX_RETRIES * INTERVAL))s" >&2
if [ -s "${ECHOSCU_ERR}" ]; then
    echo "       last error output:" >&2
    sed 's/^/       /' "${ECHOSCU_ERR}" >&2
fi
exit 1
