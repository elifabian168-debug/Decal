#!/bin/bash
# Compiles the app's sources (and the screen saver's) together with Tests/SelfTest/main.swift and runs
# the checks, then loads the built screen saver bundle the way macOS does and checks it too.
# Everything happens in a throwaway folder; your real widgets, wallpaper and screen saver are never touched.
# Widgets flash on screen for a few seconds while it runs.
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

WORK="${DECAL_TEST_DIR:-$(mktemp -d)}"
mkdir -p "$WORK"
SOURCES=()
while IFS= read -r -d '' file; do
    [[ "$file" == "Sources/Decal/main.swift" ]] || SOURCES+=("$file")
done < <(find Sources/Decal Sources/Saver -name '*.swift' -print0 | sort -z)

# The screen saver bundle, built as for real, and the program that loads it.
Scripts/build-saver.sh "$WORK" >/dev/null
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -o "$WORK/saverload" Tests/SaverLoad/main.swift
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-name DecalSelfTest \
    -o "$WORK/selftest" "${SOURCES[@]}" Tests/SelfTest/main.swift

# The self-test's Decal and screen saver talk only to each other (never to the real ones), through a
# folder in the throwaway one.
export DECAL_SAVER_TAG="selftest-$$"
export DECAL_SAVER_FOLDER="$WORK/data/ScreenSaver"
DECAL_DATA_DIR="$WORK/data" "$WORK/selftest" "$WORK"
# The checks leave a fresh snapshot for the bundle to show.
DECAL_SAVER_FOLDER="$WORK/saver-fixture" DECAL_SAVER_EXPECT="Fixture Song" \
    "$WORK/saverload" "$WORK/Decal Now Playing.saver" ${DECAL_SNAPSHOT_DIR:+"$DECAL_SNAPSHOT_DIR/saver-bundle.png"}
