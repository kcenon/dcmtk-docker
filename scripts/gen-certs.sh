#!/bin/bash
set -euo pipefail

# Generate a self-signed X.509 v3 CA plus server and client certificates/keys
# for the TLS profile.
# Usage: gen-certs.sh [server_cert_dir] [client_cert_dir]
#
# The CA private key (ca-key.pem) is created ephemerally inside a 0700
# temporary directory and destroyed immediately on exit, so neither
# server_cert_dir nor client_cert_dir ever persists ca-key.pem.
# When client_cert_dir differs from server_cert_dir, server-key.pem and
# server-cert.pem stay exclusively in server_cert_dir, while client_cert_dir
# receives only ca-cert.pem, client-cert.pem, and client-key.pem.
#
# Certificates are regenerated if missing, near expiry, failing chain/purpose
# verification, persisting a legacy ca-key.pem, or if TLS_SERVER_SAN changes.
#
# Self-signed test certificates only - NOT for production use.

SERVER_DIR="${1:-${TLS_CERT_DIR:-/dicom/certs}}"
CLIENT_DIR="${2:-${SERVER_DIR}}"
DAYS="${TLS_CERT_DAYS:-365}"
SAN="${TLS_SERVER_SAN:-DNS:pacs-server,DNS:pacs-server-2,DNS:storescp-receiver,DNS:localhost,IP:127.0.0.1}"

SAN_SIG=$(printf '%s\n' "${SAN}" | sha256sum | awk '{print "san=" $1}')
CHECKEND_SECS=3600
if [ "${DAYS}" -le 1 ]; then
    CHECKEND_SECS=60
fi

mkdir -p "${SERVER_DIR}" "${CLIENT_DIR}"
exec 9>"${SERVER_DIR}/.gen-certs.lock"
flock 9

has_server_material() {
    [ -s "${SERVER_DIR}/ca-cert.pem" ] \
        && [ -s "${SERVER_DIR}/server-cert.pem" ] \
        && [ -s "${SERVER_DIR}/server-key.pem" ] \
        && [ ! -e "${SERVER_DIR}/ca-key.pem" ] \
        && [ -s "${SERVER_DIR}/.san.sig" ] \
        && [ "$(cat "${SERVER_DIR}/.san.sig" 2>/dev/null || true)" = "${SAN_SIG}" ] \
        && openssl x509 -in "${SERVER_DIR}/ca-cert.pem" -noout -checkend "${CHECKEND_SECS}" >/dev/null 2>&1 \
        && openssl x509 -in "${SERVER_DIR}/server-cert.pem" -noout -checkend "${CHECKEND_SECS}" >/dev/null 2>&1 \
        && openssl verify -CAfile "${SERVER_DIR}/ca-cert.pem" -purpose sslserver "${SERVER_DIR}/server-cert.pem" >/dev/null 2>&1 \
        && grep -Eq 'DNS:|IP Address:' < <(openssl x509 -in "${SERVER_DIR}/server-cert.pem" -noout -ext subjectAltName 2>/dev/null)
}

has_client_material() {
    [ -s "${CLIENT_DIR}/ca-cert.pem" ] \
        && [ -s "${CLIENT_DIR}/client-cert.pem" ] \
        && [ -s "${CLIENT_DIR}/client-key.pem" ] \
        && [ ! -e "${CLIENT_DIR}/ca-key.pem" ] \
        && openssl x509 -in "${CLIENT_DIR}/client-cert.pem" -noout -checkend "${CHECKEND_SECS}" >/dev/null 2>&1 \
        && openssl verify -CAfile "${CLIENT_DIR}/ca-cert.pem" -purpose sslclient "${CLIENT_DIR}/client-cert.pem" >/dev/null 2>&1
}

# Idempotent only when both directories hold valid, unexpired, matching-SAN
# material and neither directory retains ca-key.pem (nor server material in client).
if has_server_material && has_client_material; then
    if [ "${CLIENT_DIR}" = "${SERVER_DIR}" ] \
       || { [ ! -e "${CLIENT_DIR}/ca-key.pem" ] \
            && [ ! -e "${CLIENT_DIR}/server-key.pem" ] \
            && [ ! -e "${CLIENT_DIR}/server-cert.pem" ]; }; then
        chmod 0640 "${CLIENT_DIR}/client-key.pem" 2>/dev/null || true
        echo "[gen-certs] certificates already present in ${SERVER_DIR} and ${CLIENT_DIR}, skipping."
        exit 0
    fi
fi

echo "[gen-certs] generating X.509 v3 TLS test certificates (server=${SERVER_DIR}, client=${CLIENT_DIR})"

TMPEXT=$(mktemp -d)
chmod 0700 "${TMPEXT}"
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

# Ephemeral certificate authority (ca-key.pem never leaves TMPEXT)
openssl req -newkey rsa:2048 -nodes \
    -keyout "${TMPEXT}/ca-key.pem" -out "${TMPEXT}/ca.csr" \
    -subj "/CN=dcmtk-docker-test-ca" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/ca.csr" \
    -signkey "${TMPEXT}/ca-key.pem" \
    -extfile "${TMPEXT}/ca.ext" \
    -out "${TMPEXT}/ca-cert.pem" -days "${DAYS}" 2>/dev/null

# Server certificate signed by the ephemeral CA with SAN + serverAuth EKU
openssl req -newkey rsa:2048 -nodes \
    -keyout "${TMPEXT}/server-key.pem" -out "${TMPEXT}/server.csr" \
    -subj "/CN=pacs-server" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/server.csr" \
    -CA "${TMPEXT}/ca-cert.pem" -CAkey "${TMPEXT}/ca-key.pem" -CAcreateserial \
    -CAserial "${TMPEXT}/ca.srl" \
    -extfile "${TMPEXT}/server.ext" \
    -out "${TMPEXT}/server-cert.pem" -days "${DAYS}" 2>/dev/null

# Client certificate signed by the ephemeral CA with clientAuth EKU
openssl req -newkey rsa:2048 -nodes \
    -keyout "${TMPEXT}/client-key.pem" -out "${TMPEXT}/client.csr" \
    -subj "/CN=dcmtk-docker-client" 2>/dev/null
openssl x509 -req -in "${TMPEXT}/client.csr" \
    -CA "${TMPEXT}/ca-cert.pem" -CAkey "${TMPEXT}/ca-key.pem" -CAserial "${TMPEXT}/ca.srl" \
    -extfile "${TMPEXT}/client.ext" \
    -out "${TMPEXT}/client-cert.pem" -days "${DAYS}" 2>/dev/null

install_atomic() {
    local mode="$1" src="$2" dst_dir="$3" dst_name="$4" tmp_dst
    tmp_dst=$(mktemp "${dst_dir}/.${dst_name}.tmp.XXXXXX")
    if ! { cp "${src}" "${tmp_dst}" && chmod "${mode}" "${tmp_dst}" && mv -f "${tmp_dst}" "${dst_dir}/${dst_name}"; }; then
        rm -f "${tmp_dst}"
        return 1
    fi
}

printf '%s\n' "${SAN_SIG}" > "${TMPEXT}/.san.sig"

install_atomic 0644 "${TMPEXT}/ca-cert.pem" "${SERVER_DIR}" "ca-cert.pem"
install_atomic 0600 "${TMPEXT}/server-key.pem" "${SERVER_DIR}" "server-key.pem"
install_atomic 0644 "${TMPEXT}/server-cert.pem" "${SERVER_DIR}" "server-cert.pem"
install_atomic 0644 "${TMPEXT}/.san.sig" "${SERVER_DIR}" ".san.sig"

install_atomic 0640 "${TMPEXT}/client-key.pem" "${CLIENT_DIR}" "client-key.pem"
install_atomic 0644 "${TMPEXT}/client-cert.pem" "${CLIENT_DIR}" "client-cert.pem"

rm -f "${SERVER_DIR}/ca-key.pem" "${CLIENT_DIR}/ca-key.pem" \
      "${SERVER_DIR}/ca-cert.srl" "${CLIENT_DIR}/ca-cert.srl"

if [ "${CLIENT_DIR}" != "${SERVER_DIR}" ]; then
    install_atomic 0644 "${TMPEXT}/ca-cert.pem" "${CLIENT_DIR}" "ca-cert.pem"
    rm -f "${CLIENT_DIR}/server-key.pem" "${CLIENT_DIR}/server-cert.pem"
fi

echo "[gen-certs] done: server(${SERVER_DIR}), client(${CLIENT_DIR})"
