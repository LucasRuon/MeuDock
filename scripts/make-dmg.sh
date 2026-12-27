#!/bin/bash
# Build and verify the disk image with the pinned release certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$#" = 0 ] || { echo 'Usage: make-dmg.sh' >&2; exit 2; }
VERSION="$(python3 - <<'PY'
import plistlib, re, sys
with open('Resources/Info.plist', 'rb') as file:
    version = plistlib.load(file)['CFBundleShortVersionString']
# Three numbers, the only form install.sh accepts.
if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
    sys.exit('Invalid app version.')
print(version)
PY
)"
DMG="build/MeuDock-$VERSION.dmg"
rm -f "$DMG" "$DMG.sha256"
SIGNER="$(python3 - <<'PY'
from pathlib import Path
import re
path = Path('scripts/install.sh')
match = re.search(r'^SIGNER="([0-9a-fA-F]{40})"$', path.read_text() if path.exists() else '', re.M)
print(match[1].lower() if match else '')
PY
)"
missing() {
  echo 'Missing matching MeuDock certificate. Run scripts/make-signing-cert.sh, set SIGNER in scripts/install.sh, and import the saved certificate.' >&2
  exit 1
}
[ -n "$SIGNER" ] || missing
KEYCHAIN_ARGS=()
if [ -n "${MEUDOCK_SIGN_KEYCHAIN:-}" ]; then KEYCHAIN_ARGS+=("$MEUDOCK_SIGN_KEYCHAIN"); fi
IDENTITIES="$(security find-identity -p codesigning ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"})" || missing
IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' -v sha="$SIGNER" '$2 == "MeuDock" {split($1, fields, " "); if (tolower(fields[2]) == sha) {print fields[2]; exit}}')"
[ -n "$IDENTITY" ] || missing
MEUDOCK_SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh
WORK="$(mktemp -d)"
MOUNT="$WORK/volume"
ATTACHED=0
SUCCESS=0
cleanup() {
  if [ "$ATTACHED" = 1 ]; then hdiutil detach "$MOUNT" >/dev/null || true; fi
  rm -rf "$WORK"
  if [ "$SUCCESS" != 1 ]; then rm -f "$DMG" "$DMG.sha256"; fi
}
trap cleanup EXIT
mkdir "$WORK/stage" "$MOUNT"
cp -R build/MeuDock.app "$WORK/stage/"
# Read-only files (a dependency's license) would make the xattr command of the read-me fail.
chmod -R u+w "$WORK/stage/MeuDock.app"
# Finder attributes would break the strict signature check.
xattr -cr "$WORK/stage/MeuDock.app"
ln -s /Applications "$WORK/stage/Applications"
cp 'scripts/dmg/Read Me - Leia-me.txt' "$WORK/stage/"
cp scripts/dmg/DS_Store "$WORK/stage/.DS_Store"
hdiutil create -volname MeuDock -srcfolder "$WORK/stage" -fs APFS -format UDZO "$DMG" >/dev/null
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT" >/dev/null
ATTACHED=1
codesign --verify --strict "$MOUNT/MeuDock.app"
codesign --verify --strict "-R=identifier \"com.lucasruon.MeuDock\" and certificate leaf = H\"$SIGNER\"" "$MOUNT/MeuDock.app"
hdiutil detach "$MOUNT" >/dev/null
ATTACHED=0
(cd build && shasum -a 256 "MeuDock-$VERSION.dmg" > "MeuDock-$VERSION.dmg.sha256")
SUCCESS=1
echo "Created $DMG"
