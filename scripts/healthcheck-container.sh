#!/bin/bash
set -euo pipefail

# Role-aware container healthcheck for standalone docker run and Compose.
# Unset ROLE defaults to pacs-server; an explicitly empty or unknown ROLE fails closed.

ROLE="${ROLE-pacs-server}"
AE_TITLE="${AE_TITLE:-DCMTK_PACS}"
DICOM_PORT="${DICOM_PORT:-11112}"
TLS_ENABLED="${TLS_ENABLED:-false}"
TLS_CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"
TLS_CLIENT_CERT_DIR="${TLS_CLIENT_CERT_DIR:-${TLS_CERT_DIR}}"
READY_FILE="${TEST_CLIENT_READY_FILE:-/tmp/dcmtk-test-client.ready}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${ROLE}" in
    pacs-server)
        if command -v healthcheck-pacs.sh >/dev/null 2>&1; then
            exec healthcheck-pacs.sh
        elif [ -x "${SCRIPT_DIR}/healthcheck-pacs.sh" ]; then
            exec "${SCRIPT_DIR}/healthcheck-pacs.sh"
        else
            exit 1
        fi
        ;;
    storescp)
        if [ "${TLS_ENABLED}" = "true" ]; then
            if [ ! -s "${TLS_CLIENT_CERT_DIR}/ca-cert.pem" ] \
               || [ ! -s "${TLS_CLIENT_CERT_DIR}/client-cert.pem" ] \
               || [ ! -s "${TLS_CLIENT_CERT_DIR}/client-key.pem" ]; then
                exit 1
            fi
            exec echoscu \
                +tls "${TLS_CLIENT_CERT_DIR}/client-key.pem" "${TLS_CLIENT_CERT_DIR}/client-cert.pem" \
                +cf "${TLS_CLIENT_CERT_DIR}/ca-cert.pem" -rc \
                -aet HEALTHCHECK -aec "${AE_TITLE}" localhost "${DICOM_PORT}"
        else
            exec echoscu -aet HEALTHCHECK -aec "${AE_TITLE}" localhost "${DICOM_PORT}"
        fi
        ;;
    worklist)
        exec echoscu -aet HEALTHCHECK -aec "${AE_TITLE}" localhost "${DICOM_PORT}"
        ;;
    test-client)
        test -f "${READY_FILE}"
        ;;
    custom)
        exit 0
        ;;
    *)
        exit 1
        ;;
esac
