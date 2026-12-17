#!/usr/bin/env bash
# Generates a local self-signed CA + leaf certificate covering the two hostnames
# used by this compose stack (demo.fluxnova.local, auth.fluxnova.local).
# The CA cert is also imported into the engine container's truststore
# (see engine/docker-script.sh) so JVM->Keycloak TLS calls are trusted.
#
# Uses OpenSSL config files rather than -subj/process-substitution, since both
# are unreliable across the native-Windows vs. Git-Bash/MSYS openssl builds.
set -euo pipefail
umask 077

certDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/certs"
mkdir -p "$certDir"

cat > "$certDir/ca.cnf" <<'EOF'
[req]
distinguished_name = dn
prompt = no

[dn]
O  = FINOS
OU = Fluxnova Local Dev
CN = Fluxnova Local CA

[v3_ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF

cat > "$certDir/server.cnf" <<'EOF'
[req]
distinguished_name = dn
prompt = no
req_extensions = v3_req

[dn]
O  = FINOS
OU = Fluxnova Local Dev
CN = demo.fluxnova.local

[v3_req]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:demo.fluxnova.local,DNS:auth.fluxnova.local,DNS:localhost,IP:127.0.0.1
EOF

echo "Generating local CA..."
if [ ! -f "$certDir/ca.key" ]; then
  openssl genrsa -out "$certDir/ca.key" 4096
fi
openssl req -x509 -new -nodes -key "$certDir/ca.key" -sha256 -days 3650 \
  -config "$certDir/ca.cnf" -extensions v3_ca \
  -out "$certDir/ca.crt"

echo "Generating server key + CSR..."
openssl genrsa -out "$certDir/server.key" 2048
openssl req -new -key "$certDir/server.key" \
  -config "$certDir/server.cnf" \
  -out "$certDir/server.csr"

echo "Signing server certificate with local CA..."
openssl x509 -req -in "$certDir/server.csr" \
  -CA "$certDir/ca.crt" -CAkey "$certDir/ca.key" -CAcreateserial \
  -out "$certDir/server.crt" -days 825 -sha256 \
  -extfile "$certDir/server.cnf" -extensions v3_req

rm -f "$certDir/server.csr" "$certDir/ca.srl" "$certDir/ca.cnf" "$certDir/server.cnf"

echo ""
echo "Done. Files written to $certDir:"
echo "  ca.crt      - trust this in your browser, or add --insecure exceptions"
echo "  server.crt  - used by nginx"
echo "  server.key  - used by nginx"
echo ""
echo "Add these entries to your hosts file (/etc/hosts or C:\\Windows\\System32\\drivers\\etc\\hosts):"
echo "  127.0.0.1 demo.fluxnova.local"
echo "  127.0.0.1 auth.fluxnova.local"
