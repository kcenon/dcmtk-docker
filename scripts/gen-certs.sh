#!/bin/bash
set -euo pipefail

# Generate a self-signed X.509 v3 CA plus server and client certificates/keys
# for the TLS profile.
# Usage: gen-certs.sh [server_cert_dir] [client_cert_dir]
#
# When client_cert_dir differs from server_cert_dir, ca-key.pem and
# server-key.pem stay exclusively in server_cert_dir, while client_cert_dir
# receives only ca-cert.pem, client-cert.pem, and client-key.pem.
#
# Self-signed test certificates only - NOT for production use.

SERVER_DIR="${1:-${TLS_CERT_DIR:-/dicom/certs}}"
CLIENT_DIR="${2:-${SERVER_DIR}}"
DAYS="${TLS_CERT_DAYS:-365}"
SAN="${TLS_SERVER_SAN:-DNS:pacs-server,DNS:pacs-server-2,DNS:storescp-receiver,DNS:localhost,IP:127.0.0.1}"

mkdir -p "${SERVER_DIR}" "${CLIENT_DIR}"
exec 9>"${SERVER_DIR}/.gen-certs.lock"
flock 9

has_server_material() {
    [ -s "${SERVER_DIR}/ca-cert.pem" ] \
        && [ -s "${SERVER_DIR}/ca-key.pem" ] \
        && [ -s "${SERVER_DIR}/server-cert.pem" ] \
        && [ -s "${SERVER_DIR}/server-key.pem" ] \
        && grep -q 'DNS:' < <(openssl x509 -in "${SERVER_DIR}/server-cert.pem" -noout -ext subjectAltName 2>/dev/null)
}

has_client_material() {
    [ -s "${CLIENT_DIR}/ca-cert.pem" ] \
        && [ -s "${CLIENT_DIR}/client-cert.pem" ] \
        && [ -s "${CLIENT_DIR}/client-key.pem" ]
}

# Idempotent only when both server and client directories hold valid v3 material
# and the client directory does not contain server/CA private keys when split.
if has_server_material && has_client_material; then
    if [ "${CLIENT_DIR}" = "${SERVER_DIR}" ] \
       || { [ ! -e "${CLIENT_DIR}/ca-key.pem" ] && [ ! -e "${CLIENT_DIR}/server-key.pem" ]; }; then
        chmod 0640 "${CLIENT_DIR}/client-key.pem" 2>/dev/null || true
        echo "[gen-certs] certificates already present in ${SERVER_DIR} and ${CLIENT_DIR}, skipping."
        exit 0
    fi
fi

echo "[gen-certs] generating X.509 v3 TLS test certificates (server=${SERVER_DIR}, client=${CLIENT_DIR})"

TMPEXT=$(mktemp -d)
trap 'rm -rf "${TMPEXT}"' EXIT

cat > "${TMPEXT}/ca.ext" <<'EOF'
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
EOF

cat > "${TMPEXT}/server.ext" <<EOF
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
subjectAltName=${SAN}
EOF

cat > "${TMPEXT}/client.ext" <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
EOF

# Certificate authority (private key stays in SERVER_DIR only)
openssl req -newkey rsa:2048 -nodes \
    -keyout "${SERVER_DIR}/ca-key.pem" -out "${TMPEXT}/ca.csr" \
    -subj "/CN=dcmtk-docker-test-ca" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/ca.csr" \
    -signkey "${SERVER_DIR}/ca-key.pem" \
    -extfile "${TMPEXT}/ca.ext" \
    -out "${SERVER_DIR}/ca-cert.pem" -days "${DAYS}" 2>/dev/null

# Server certificate signed by the CA with SAN + serverAuth EKU
openssl req -newkey rsa:2048 -nodes \
    -keyout "${SERVER_DIR}/server-key.pem" -out "${TMPEXT}/server.csr" \
    -subj "/CN=pacs-server" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/server.csr" \
    -CA "${SERVER_DIR}/ca-cert.pem" -CAkey "${SERVER_DIR}/ca-key.pem" -CAcreateserial \
    -CAserial "${TMPEXT}/ca.srl" \
    -extfile "${TMPEXT}/server.ext" \
    -out "${SERVER_DIR}/server-cert.pem" -days "${DAYS}" 2>/dev/null

# Client certificate signed by the CA with clientAuth EKU
openssl req -newkey rsa:2048 -nodes \
    -keyout "${CLIENT_DIR}/client-key.pem" -out "${TMPEXT}/client.csr" \
    -subj "/CN=dcmtk-docker-client" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/client.csr" \
    -CA "${SERVER_DIR}/ca-cert.pem" -CAkey "${SERVER_DIR}/ca-key.pem" -CAserial "${TMPEXT}/ca.srl" \
    -extfile "${TMPEXT}/client.ext" \
    -out "${CLIENT_DIR}/client-cert.pem" -days "${DAYS}" 2>/dev/null

chmod 0600 "${SERVER_DIR}/ca-key.pem" "${SERVER_DIR}/server-key.pem"
chmod 0640 "${CLIENT_DIR}/client-key.pem"
chmod 0644 "${SERVER_DIR}/ca-cert.pem" "${SERVER_DIR}/server-cert.pem" "${CLIENT_DIR}/client-cert.pem"

if [ "${CLIENT_DIR}" != "${SERVER_DIR}" ]; then
    cp "${SERVER_DIR}/ca-cert.pem" "${CLIENT_DIR}/ca-cert.pem"
    chmod 0644 "${CLIENT_DIR}/ca-cert.pem"
    rm -f "${CLIENT_DIR}/ca-key.pem" "${CLIENT_DIR}/server-key.pem" "${CLIENT_DIR}/server-cert.pem" "${CLIENT_DIR}/ca-cert.srl"
fi

echo "[gen-certs] done: server(${SERVER_DIR}), client(${CLIENT_DIR})"
