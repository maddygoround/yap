#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="Yap Local Dev"
OPENSSL_BIN="/usr/bin/openssl"

if security find-identity -v -p codesigning | grep -Fq "\"$CERT_NAME\""; then
  echo "Code-signing identity '$CERT_NAME' is already installed and trusted."
  exit 0
fi

KEYCHAIN="$(security default-keychain -d user | sed -e 's/^[[:space:]]*//' -e 's/^"//' -e 's/"$//')"
if [[ -z "$KEYCHAIN" || ! -f "$KEYCHAIN" ]]; then
  echo "error: could not locate default user keychain (got: '$KEYCHAIN')" >&2
  exit 1
fi

umask 077
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[ dn ]
CN = $CERT_NAME

[ v3_codesign ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP_DIR/cert.key" \
  -out "$TMP_DIR/cert.crt" \
  -days 3650 \
  -config "$TMP_DIR/openssl.cnf"

P12_PASS="$("$OPENSSL_BIN" rand -hex 16)"

"$OPENSSL_BIN" pkcs12 -export \
  -inkey "$TMP_DIR/cert.key" \
  -in "$TMP_DIR/cert.crt" \
  -out "$TMP_DIR/cert.p12" \
  -name "$CERT_NAME" \
  -passout "pass:$P12_PASS"

security import "$TMP_DIR/cert.p12" \
  -k "$KEYCHAIN" \
  -f pkcs12 \
  -t agg \
  -P "$P12_PASS" \
  -T /usr/bin/codesign

security add-trusted-cert \
  -r trustRoot \
  -p codeSign \
  -k "$KEYCHAIN" \
  "$TMP_DIR/cert.crt"

if ! security find-identity -v -p codesigning | grep -Fq "\"$CERT_NAME\""; then
  echo "error: '$CERT_NAME' was imported but is not listed as a valid code-signing identity." >&2
  exit 1
fi

echo "Created and trusted '$CERT_NAME' in $KEYCHAIN."
echo "Rebuild with ./scripts/bundle-app.sh to sign Yap.app with it."
