#!/bin/zsh
# Builds and assembles a signed build/MeuDock.app. With --install, installs it in /Applications, or updates
# the copy there: nothing happens when that copy is from this commit or from a later one.
# For the tests: MEUDOCK_DEST (folder that holds the app).
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALLED="${MEUDOCK_DEST:-/Applications}/MeuDock.app"
# Empty with uncommitted changes: such a build matches no commit, so it always updates.
COMMIT=""
[[ -z "$(git status --porcelain 2>/dev/null)" ]] && COMMIT=$(git rev-parse --verify -q HEAD 2>/dev/null || true)
if [[ "${1:-}" == "--install" && -n "$COMMIT" ]]; then
  PREVIOUS=$(plutil -extract MeuDockCommit raw "$INSTALLED/Contents/Info.plist" 2>/dev/null || true)
  if [[ "$PREVIOUS" == "$COMMIT" ]]; then
    echo "$INSTALLED is up to date (${COMMIT:0:7}). Nothing to do."
    exit 0
  fi
  if git merge-base --is-ancestor "$COMMIT" "$PREVIOUS" 2>/dev/null; then
    echo "$INSTALLED (${PREVIOUS:0:7}) is newer than this folder (${COMMIT:0:7}). Nothing to do."
    exit 0
  fi
fi
IDENTITY="${MEUDOCK_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
fi
IDENTITY="${IDENTITY:--}"
SIGN_ARGS=(--force --sign "$IDENTITY")
if [[ -n "${MEUDOCK_SIGN_KEYCHAIN:-}" ]]; then
  SIGN_ARGS+=(--keychain "$MEUDOCK_SIGN_KEYCHAIN")
fi
swift build -c release --arch arm64
APP=build/MeuDock.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN=$(swift build -c release --arch arm64 --show-bin-path)
cp "$BIN/MeuDock" "$APP/Contents/MacOS/MeuDock"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -z "$COMMIT" ]] || plutil -insert MeuDockCommit -string "$COMMIT" "$APP/Contents/Info.plist"
# mediaremote-adapter (BSD-3): script, framework and license, for the music widget.
mkdir -p "$APP/Contents/Frameworks"
./scripts/build-mediaremote.sh "$APP/Contents/Frameworks"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cp Vendor/mediaremote-adapter/LICENSE "$APP/Contents/Resources/LICENSE-mediaremote-adapter.txt"
codesign "${SIGN_ARGS[@]}" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
# Voulum (MIT): the per-app volume limiter was adapted from it.
cp Vendor/voulum/LICENSE "$APP/Contents/Resources/LICENSE-voulum.txt"
# English is the source language; Portuguese translations are in pt.lproj.
cp -R Resources/en.lproj Resources/pt.lproj "$APP/Contents/Resources/"
# Custom widget examples (gallery: "Install examples").
cp -R Resources/WidgetExamples "$APP/Contents/Resources/"
# Theme fonts (OFL 1.1), with their licenses alongside.
cp -R Resources/Fonts "$APP/Contents/Resources/"
# SwiftTerm (MIT), the dock's terminal.
cp .build/checkouts/SwiftTerm/LICENSE "$APP/Contents/Resources/LICENSE-SwiftTerm.txt"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign "${SIGN_ARGS[@]}" --identifier com.lucasruon.MeuDock "$APP"
echo "Built: $APP (signature: ${IDENTITY/#%-/ad-hoc})"
if [[ "${1:-}" == "--install" ]]; then
  # Only the app at the destination quits: agent hooks and the command line start with "--", and test
  # copies live elsewhere. SIGTERM is the way out that gives Apple's Dock back.
  running() {
    ps -xww -o pid=,command= | awk -v exe="$INSTALLED/Contents/MacOS/MeuDock" \
      '{ pid = $1; sub(/^ *[0-9]+ +/, "") } index($0 " ", exe " ") == 1 && index($0, exe " --") != 1 { print pid }'
  }
  PIDS=($(running))
  if (( ${#PIDS} )); then
    kill $PIDS 2>/dev/null || true
    for _ in {1..50}; do [[ -z "$(running)" ]] && break; sleep 0.2; done
    [[ -z "$(running)" ]] || { echo "MeuDock did not quit, so it was not replaced." >&2; exit 1; }
  fi
  # Updates the copy in place: there is never a second one.
  mkdir -p "$INSTALLED"
  rsync -a --delete "$APP/" "$INSTALLED/"
  rm -rf "$APP"   # keep only the installed copy, with no duplicate in Spotlight
  open "$INSTALLED"
  echo "Installed in $INSTALLED"
fi
