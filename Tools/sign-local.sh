#!/bin/bash
# Stable per-user local signing, without a trusted root or a developer account.
set -euo pipefail
umask 077
app=${1:?Specify Kitly.app}
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.kitly.app ]] || exit 1
dir="$HOME/Library/Application Support/Kitly/Signing"
mkdir -p "$dir"
tmp=$(mktemp -d "$dir/work.XXXXXX")
kc="$tmp/build.keychain-db"
cleanup() {
  if [[ -e "$kc" ]]; then security delete-keychain "$kc" >/dev/null || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
if [[ ! -f "$dir/identity.p12" ]]; then
  cat > "$tmp/config" <<'CONFIG'
[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=Kitly Local Code Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
CONFIG
  /usr/bin/openssl req -new -x509 -newkey rsa:3072 -nodes -config "$tmp/config" -days 3650 -keyout "$tmp/key.pem" -out "$tmp/public.pem" 2>"$tmp/key.log" || { cat "$tmp/key.log"; exit 1; }
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/public.pem" -out "$tmp/id.p12" -passout pass:
  ln "$tmp/id.p12" "$dir/identity.p12"
fi
pw=$(/usr/bin/openssl rand -hex 24)
security create-keychain -p "$pw" "$kc"
security unlock-keychain -p "$pw" "$kc"
/usr/bin/openssl pkcs12 -in "$dir/identity.p12" -nodes -passin pass: -out "$tmp/keypair.pem"
/usr/bin/openssl pkcs12 -export -in "$tmp/keypair.pem" -out "$tmp/import.p12" -passout "pass:$pw"
security import "$tmp/import.p12" -k "$kc" -P "$pw" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$kc" >/dev/null
fingerprint=$(security find-certificate -c 'Kitly Local Code Signing' -Z "$kc" | awk '/SHA-1 hash:/{print $NF}')
[[ ${#fingerprint} == 40 ]]
codesign --force --options runtime --timestamp=none --keychain "$kc" --sign "$fingerprint" "$app"
codesign --verify --deep --strict "$app"
