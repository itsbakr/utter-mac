#!/usr/bin/env bash
# Creates a self-signed code-signing identity named $SIGN_IDENTITY_NAME in the login keychain, without sudo.
# Run it once. TCC keys Accessibility and Microphone grants to the signature's designated requirement:
# an ad-hoc signature changes on every build, a stable identity does not, so grants survive rebuilds.
# Trust settings are not needed: codesign signs with an untrusted certificate and TCC compares the requirement.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=app-identity.env
source "$ROOT/scripts/app-identity.env"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
# The system LibreSSL writes a PKCS#12 that `security import` accepts; Homebrew's OpenSSL 3 would need -legacy.
OPENSSL=/usr/bin/openssl

identity_hash() {
  security find-identity -p codesigning 2>/dev/null \
    | awk -v n="\"$SIGN_IDENTITY_NAME\"" 'index($0, n) {print $2; exit}' || true
}

if [[ -n "$(identity_hash)" ]]; then
  echo "'$SIGN_IDENTITY_NAME' already exists. Nothing to do."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no

[dn]
CN = $SIGN_IDENTITY_NAME

[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf"
PASS="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$SIGN_IDENTITY_NAME" \
  -out "$TMP/id.p12" -passout "pass:$PASS"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
echo "Imported '$SIGN_IDENTITY_NAME' into the login keychain."

if [[ -t 0 ]]; then
  read -r -p "Let codesign use the new key without a dialog? This asks for your login keychain password. [y/N] " answer
  if [[ "$answer" =~ ^[Yy]$ ]]; then
    read -r -s -p "Login keychain password: " KC_PASS
    echo
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -l "$SIGN_IDENTITY_NAME" \
      -k "$KC_PASS" "$KEYCHAIN" >/dev/null \
      || echo "Could not update the key's partition list; the first signing shows one 'Always Allow' dialog."
    unset KC_PASS
  else
    echo "Skipped. The first signing shows one dialog: choose 'Always Allow'."
  fi
fi

HASH="$(identity_hash)"
if [[ -z "$HASH" ]]; then
  echo "The identity was imported but codesign cannot see it. Check Keychain Access for '$SIGN_IDENTITY_NAME'." >&2
  exit 1
fi
cp /usr/bin/true "$TMP/true"
codesign --force --sign "$HASH" --timestamp=none "$TMP/true"
codesign --verify "$TMP/true"
echo "Done. Rebuild with scripts/build-app.sh --install, then grant Accessibility and Microphone to ~/Applications/$APP_NAME.app once."
