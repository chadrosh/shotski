#!/bin/zsh
# For people building Shotski from source: creates a self-signed code-signing identity in your
# login keychain so macOS keeps the Screen Recording permission across rebuilds.
# (Not needed to run a downloaded release, and not used for releases, which use a Developer ID.)
#
#   scripts/make-signing-identity.sh            -> "Shotski Local Signing"
#   then add  SIGN_IDENTITY="Shotski Local Signing"  to .local.env
set -e
NAME=${1:-"Shotski Local Signing"}
if security find-identity -p codesigning | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists."; exit 0
fi
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=$(/usr/bin/openssl rand -hex 12)
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout "pass:$PASS"
security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASS" -T /usr/bin/codesign
echo "Created \"$NAME\". Add this line to .local.env:"
echo "SIGN_IDENTITY=\"$NAME\""
