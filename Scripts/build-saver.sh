#!/bin/bash
# Builds Decal's screen saver, "Decal Now Playing.saver", into the folder given (build by default).
#   Scripts/build-saver.sh [folder]
# Used by build.sh (which puts it inside Decal.app) and by selftest.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

# Xcode, when selected but not usable yet (its license not accepted), makes swiftc refuse to run:
# use the Command Line Tools instead. Set DEVELOPER_DIR yourself to override.
CLT=/Library/Developer/CommandLineTools
if [[ -z "${DEVELOPER_DIR:-}" && -d "$CLT" ]] && ! swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR="$CLT"
fi
# With the Command Line Tools, the default SDK can be newer than the Swift compiler (SDK 27.0 vs
# Swift 6.3 here), which fails to compile. Pin the SDK that matches. Set SDKROOT yourself to override;
# with a working Xcode the default is left alone.
if [[ -z "${SDKROOT:-}" && "${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null)}" == "$CLT"* ]]; then
    if [[ -d "$CLT/SDKs/MacOSX26.sdk" ]]; then export SDKROOT="$CLT/SDKs/MacOSX26.sdk"; fi
fi

OUT="${1:-build}"
SAVER="$OUT/Decal Now Playing.saver"
mkdir -p "$OUT"

# The screen saver's own sources, and the pieces it shares with the app (song, lyrics, colors, views).
SOURCES=()
while IFS= read -r -d '' file; do SOURCES+=("$file"); done < <(find Sources/Saver Sources/Decal/Shared -name '*.swift' -print0 | sort -z)

rm -rf "$SAVER"
mkdir -p "$SAVER/Contents/MacOS"
# A loadable bundle (what macOS's screen saver host opens), not an app or a library.
swiftc -O -swift-version 5 -parse-as-library \
    -target "$(uname -m)-apple-macosx13.0" \
    -module-name DecalNowPlaying \
    -emit-executable -Xlinker -bundle \
    -o "$SAVER/Contents/MacOS/DecalNowPlaying" \
    "${SOURCES[@]}"

# Same version as the app, so an installed copy can tell it's out of date.
cp Resources/Saver-Info.plist "$SAVER/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$SAVER/Contents/Info.plist"
codesign --force --sign - "$SAVER" >/dev/null 2>&1
echo "Built $SAVER"
