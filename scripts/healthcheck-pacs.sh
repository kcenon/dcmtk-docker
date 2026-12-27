#!/bin/bash
set -euo pipefail

# Runtime-aware PACS container healthcheck for dcmqrscp.
# Automatically adapts to cleartext permissive (ANY), cleartext restricted
# (all_peers whitelist), and mTLS (TLS_ENABLED=true) modes regardless of
# Compose overlay ordering.

AE_TITLE="${AE_TITLE:-DCMTK_PACS}"
DICOM_PORT="${DICOM_PORT:-11112}"
TLS_ENABLED="${TLS_ENABLED:-false}"
TLS_CERT_DIR="${TLS_CERT_DIR:-/dicom/certs}"
TLS_CLIENT_CERT_DIR="${TLS_CLIENT_CERT_DIR:-${TLS_CERT_DIR}}"
PACS_CFG="${PACS_CFG:-/tmp/dcmqrscp.cfg}"

if [ "${TLS_ENABLED}" = "true" ]; then
    if [ ! -s "${TLS_CLIENT_CERT_DIR}/ca-cert.pem" ] \
       || [ ! -s "${TLS_CLIENT_CERT_DIR}/client-cert.pem" ] \
       || [ ! -s "${TLS_CLIENT_CERT_DIR}/client-key.pem" ]; then
        exit 1
    fi

    san_ext=""
    if [ -s "${TLS_CERT_DIR}/server-cert.pem" ]; then
        san_ext=$(openssl x509 -in "${TLS_CERT_DIR}/server-cert.pem" \
            -noout -ext subjectAltName 2>/dev/null || true)
    fi

    connect_target="localhost:${DICOM_PORT}"
    set --
    if grep -Eq '(^|[,[:space:]])DNS:localhost($|[,[:space:]])' <<<"${san_ext}"; then
        set -- -servername localhost -verify_hostname localhost
    elif grep -Eq '(^|[,[:space:]])IP Address:127\.0\.0\.1($|[,[:space:]])' <<<"${san_ext}"; then
        connect_target="127.0.0.1:${DICOM_PORT}"
        set -- -verify_ip 127.0.0.1
    fi

    exec openssl s_client \
        -connect "${connect_target}" \
        "$@" \
        -CAfile "${TLS_CLIENT_CERT_DIR}/ca-cert.pem" \
        -cert "${TLS_CLIENT_CERT_DIR}/client-cert.pem" \
        -key "${TLS_CLIENT_CERT_DIR}/client-key.pem" \
        -verify_return_error </dev/null >/dev/null 2>&1
elif { [ -f "${PACS_CFG}" ] && ! grep -Eq '^[[:space:]]*[^#].*[[:space:]]ANY[[:space:]]*$' "${PACS_CFG}"; } \
     || [[ "${CONFIG_TEMPLATE:-}" == *restricted* ]]; then
    exec nc -z localhost "${DICOM_PORT}"
else
    exec echoscu -aec "${AE_TITLE}" localhost "${DICOM_PORT}"
fi
