#!/bin/bash
# Regenerates Resources/AppIcon.icns from Scripts/make-icon.swift.
# Only needed if you change the icon drawing; the .icns is kept in Resources.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${SDKROOT:-}" && "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools* ]]; then
    CLT_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
    if [[ -d "$CLT_SDK" ]]; then export SDKROOT="$CLT_SDK"; fi
fi

WORK="${DECAL_TEST_DIR:-$(mktemp -d)}"
mkdir -p "$WORK/AppIcon.iconset"
swiftc -swift-version 5 -o "$WORK/make-icon" Scripts/make-icon.swift
"$WORK/make-icon" "$WORK/icon-1024.png"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$WORK/icon-1024.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$WORK/icon-1024.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns (preview: $WORK/icon-1024.png)"
