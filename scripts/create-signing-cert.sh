#!/bin/zsh
# Creates a self-signed code-signing certificate ("LocalFlow Self-Signed") in the login keychain.
# Signing every build with the same certificate keeps macOS permissions (Accessibility, Screen &
# System Audio Recording) across rebuilds. Run once; build.sh uses it automatically.
set -euo pipefail
NAME="LocalFlow Self-Signed"
if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "\"$NAME\" already exists."
  exit 0
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/cert.p12" \
  -passout pass:localflow -name "$NAME" 2>/dev/null
security import "$TMP/cert.p12" -k ~/Library/Keychains/login.keychain-db -P localflow -T /usr/bin/codesign
echo "Created \"$NAME\" in your login keychain."
