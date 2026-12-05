#!/bin/sh
# Creates "Kindle Screen Local Signing", a self-signed code-signing certificate, in the login
# keychain. build.sh signs the app with it, so macOS keeps the app's Screen Recording permission
# when it is rebuilt (an unsigned/ad-hoc app counts as a new app after every build).
# The certificate stays on this Mac and is only good for signing apps you build yourself.
# To remove it: Keychain Access → login → My Certificates → "Kindle Screen Local Signing" → Delete.
set -e
NAME="Kindle Screen Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists."
  exit 0
fi
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cat > "$W/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/key.pem" -out "$W/cert.pem" \
  -days 3650 -config "$W/cert.cnf" 2>/dev/null
PASS=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$W/key.pem" -in "$W/cert.pem" -name "$NAME" \
  -out "$W/id.p12" -passout "pass:$PASS"
security import "$W/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "Created \"$NAME\". Now run mac/build.sh."
