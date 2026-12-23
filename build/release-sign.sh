#!/bin/sh
# Signs the release ZIP for the in-car updater (development/Installer-updates.md).
#
#   RELEASE_SIGNING_KEY=<PEM private key> sh build/release-sign.sh <zip> <public-key.pem>
#
# Writes <zip>.sig. Without a private key and a public key it only says so. One
# without the other fails: cars could not verify such a release.
set -eu

fail() {
  echo "::error::$*" >&2
  exit 1
}

[ $# -eq 2 ] || fail "usage: sh build/release-sign.sh <zip> <public-key.pem>"
zip=$1
public=$2

if [ -z "${RELEASE_SIGNING_KEY:-}" ]; then
  [ ! -f "$public" ] || fail "$public is in the package, but the RELEASE_SIGNING_KEY secret is not set."
  echo "No release signing key is configured; the release is not signed for in-car updates."
  exit 0
fi
[ -f "$public" ] || fail "RELEASE_SIGNING_KEY is set, but $public is not in the tagged commit."

umask 077
private=$(mktemp)
trap 'rm -f "$private"' EXIT
printf '%s\n' "$RELEASE_SIGNING_KEY" > "$private"
openssl dgst -sha256 -sign "$private" -out "$zip.sig" "$zip" || fail "Could not sign $zip."
openssl dgst -sha256 -verify "$public" -signature "$zip.sig" "$zip" ||
  fail "RELEASE_SIGNING_KEY does not belong to $public."
