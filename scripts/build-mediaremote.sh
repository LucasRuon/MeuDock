#!/bin/zsh
# Builds MediaRemoteAdapter.framework (mediaremote-adapter, BSD-3) from Vendor/.
# Usage: scripts/build-mediaremote.sh DEST (folder where the .framework is created).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=Vendor/mediaremote-adapter
DEST=${1:?destination}
FW="$DEST/MediaRemoteAdapter.framework"
CACHE=.build/mediaremote/MediaRemoteAdapter
mkdir -p .build/mediaremote
# Recompiles only if a source changed.
if [[ ! -f $CACHE ]] || [[ -n "$(find $SRC -newer $CACHE -name '*.[mh]' -print -quit)" ]]; then
  clang -dynamiclib -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc -fvisibility=default -O2 \
    -I$SRC/include -I$SRC/src \
    -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
    -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
    $SRC/src/adapter/*.m $SRC/src/private/*.m $SRC/src/utility/*.m \
    -o $CACHE
fi
rm -rf "$FW"
mkdir -p "$FW/Versions/A/Resources"
cp $CACHE "$FW/Versions/A/MediaRemoteAdapter"
cat > "$FW/Versions/A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
<key>CFBundleIdentifier</key><string>com.lucasruon.MeuDock.MediaRemoteAdapter</string>
<key>CFBundleName</key><string>MediaRemoteAdapter</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>0.1.0</string>
</dict></plist>
PLIST
ln -s A "$FW/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$FW/MediaRemoteAdapter"
ln -s Versions/Current/Resources "$FW/Resources"
