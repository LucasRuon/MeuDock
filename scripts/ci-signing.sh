#!/bin/bash
# Import the release certificate without changing the user's keychain search list.
set -euo pipefail
umask 077
STATE="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/meudock-signing"
KEYCHAIN="$STATE/meudock-signing.keychain-db"
LIST="$STATE/keychains.txt"
restore() {
  [ -f "$LIST" ] || return 0
  local keys=() key
  while IFS= read -r key; do [ -z "$key" ] || keys+=("$key"); done < "$LIST"
  security list-keychains -d user -s ${keys[@]+"${keys[@]}"}
}
cleanup() {
  if [ -e "$KEYCHAIN" ]; then security delete-keychain "$KEYCHAIN" >/dev/null; fi
  restore
  rm -rf "$STATE"
}
case "${1:-}" in
  cleanup) cleanup; exit 0 ;;
  import) ;;
  *) echo 'Usage: ci-signing.sh import | cleanup' >&2; exit 2 ;;
esac
if [ -z "${MEUDOCK_SIGN_P12:-}" ] || [ -z "${MEUDOCK_SIGN_P12_PASSWORD:-}" ]; then
  echo 'Missing signing secrets: MEUDOCK_SIGN_P12 and MEUDOCK_SIGN_P12_PASSWORD are required.' >&2
  exit 1
fi
mkdir "$STATE" || { echo 'Signing state already exists; run cleanup first.' >&2; exit 1; }
trap 'status=$?; if [ "$status" != 0 ]; then cleanup; fi' EXIT
security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//' > "$STATE/keychains.pending"
mv "$STATE/keychains.pending" "$LIST"
python3 - "$STATE/certificate.p12" <<'PY'
import base64, os, pathlib, sys
try:
    data = base64.b64decode(''.join(os.environ['MEUDOCK_SIGN_P12'].split()), validate=True)
    if not data:
        raise ValueError()
except ValueError:
    sys.exit('Invalid signing certificate base64.')
pathlib.Path(sys.argv[1]).write_bytes(data)
PY
PASSWORD="$(openssl rand -hex 24)"
security create-keychain -p "$PASSWORD" "$KEYCHAIN" >/dev/null
restore
security set-keychain-settings "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$STATE/certificate.p12" -k "$KEYCHAIN" -f pkcs12 -P "$MEUDOCK_SIGN_P12_PASSWORD" -T /usr/bin/codesign >/dev/null 2>&1 ||
  { echo 'Could not import the signing certificate. Check MEUDOCK_SIGN_P12 and MEUDOCK_SIGN_P12_PASSWORD.' >&2; exit 1; }
rm "$STATE/certificate.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null 2>&1
IDENTITY="$(security find-identity -p codesigning "$KEYCHAIN" | awk -F'"' '$2 == "MeuDock" {print $2; exit}')"
[ "$IDENTITY" = MeuDock ] || { echo 'The secret has no MeuDock signing certificate.' >&2; exit 1; }
if [ -n "${GITHUB_ENV:-}" ]; then printf 'MEUDOCK_SIGN_KEYCHAIN=%s\n' "$KEYCHAIN" >> "$GITHUB_ENV"; fi
printf 'MEUDOCK_SIGN_KEYCHAIN=%s\n' "$KEYCHAIN"
