#!/bin/bash
# Builds build/Decal.app from the Swift sources.
#   Scripts/build.sh            build only
#   Scripts/build.sh --install  build, copy to ~/Applications, and relaunch
set -euo pipefail
cd "$(dirname "$0")/.."

source Scripts/toolchain.sh # a Swift toolchain that works on this Mac

APP=build/Decal.app
mkdir -p build

# Every Swift file under Sources/Decal, including the Spotify, Lyrics and NowPlaying folders.
SOURCES=()
while IFS= read -r -d '' file; do SOURCES+=("$file"); done < <(find Sources/Decal -name '*.swift' -print0 | sort -z)

echo "Compiling…"
swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macosx13.0" \
    -module-name Decal \
    -o build/Decal \
    "${SOURCES[@]}"

echo "Compiling the screen saver…"
Scripts/build-saver.sh build >/dev/null

echo "Bundling…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv build/Decal "$APP/Contents/MacOS/Decal"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
# Decal carries its screen saver, and installs it from there (Studio › Screen Saver).
mv "build/Decal Now Playing.saver" "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null 2>&1
# Only the installed copy should answer decal:// links, so keep this build out of Launch Services.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
    DEST="$HOME/Applications/Decal.app"
    # Only ever replace the one bundle this script installs.
    [[ "$DEST" == /*/Applications/Decal.app ]] || { echo "Refusing to replace unexpected path: $DEST"; exit 1; }
    pkill -x Decal >/dev/null 2>&1 || true
    sleep 0.5
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    # Leave a single Decal on disk, so decal:// links (such as the Spotify sign-in) always reach the installed one.
    "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
    rm -rf "$APP"
    "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
    # Decal's screen saver too, so a new build replaces it even when its version number hasn't changed.
    SAVERS="$HOME/Library/Screen Savers"
    SAVER_DEST="$SAVERS/Decal Now Playing.saver"
    [[ "$SAVER_DEST" == /*"/Library/Screen Savers/Decal Now Playing.saver" ]] || { echo "Refusing to replace unexpected path: $SAVER_DEST"; exit 1; }
    mkdir -p "$SAVERS"
    rm -rf "$SAVER_DEST"
    cp -R "$DEST/Contents/Resources/Decal Now Playing.saver" "$SAVER_DEST"
    # macOS keeps a screen saver loaded once it has shown; its host quits so the new version loads next time.
    pkill -f "legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver" >/dev/null 2>&1 || true
    open "$DEST"
    echo "Installed and launched $DEST, and the screen saver in $SAVERS"
fi
