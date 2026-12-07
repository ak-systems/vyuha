#!/bin/sh
# Writes a self-signed code-signing identity, "Vyuha Local Signing", as a
# PKCS#12 file. Releases are signed with one such identity (the SIGNING_P12
# secret) so that macOS sees every version as the same app and keeps its
# Accessibility grant; an ad-hoc signed build is a new app each time.
# The certificate is trusted for nothing. Replacing it costs one re-grant.
# Usage: make-signing-cert.sh <out.p12> <password>
set -eu
out="$1"
password="$2"
name="Vyuha Local Signing"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CFG

# The system LibreSSL: its PKCS#12 output is the format `security` reads.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cfg" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
  -out "$out" -name "$name" -passout "pass:$password"
echo "wrote $out (valid 20 years)"
