#!/bin/bash
# Compiles the app's sources (and the screen saver's) together with Tests/SelfTest/main.swift and runs
# the checks, then loads the built screen saver bundle the way macOS does and checks it too.
# Everything happens in a throwaway folder; your real widgets, wallpaper and screen saver are never touched.
# Widgets flash on screen for a few seconds while it runs.
set -euo pipefail
cd "$(dirname "$0")/.."

source Scripts/toolchain.sh # a Swift toolchain that works on this Mac

WORK="${DECAL_TEST_DIR:-$(mktemp -d)}"
mkdir -p "$WORK"
SOURCES=()
while IFS= read -r -d '' file; do
    [[ "$file" == "Sources/Decal/main.swift" ]] || SOURCES+=("$file")
done < <(find Sources/Decal Sources/Saver -name '*.swift' -print0 | sort -z)

# The screen saver bundle, built as for real, and the program that loads it.
Scripts/build-saver.sh "$WORK" >/dev/null
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -o "$WORK/saverload" Tests/SaverLoad/main.swift Tests/Shared/*.swift
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-name DecalSelfTest \
    -o "$WORK/selftest" "${SOURCES[@]}" Tests/SelfTest/main.swift Tests/Shared/*.swift

# The self-test's Decal and screen saver talk only to each other (never to the real ones), through a
# folder in the throwaway one.
export DECAL_SAVER_TAG="selftest-$$"
export DECAL_SAVER_FOLDER="$WORK/data/ScreenSaver"
# Both parts always run; the script fails if either does.
status=0
DECAL_DATA_DIR="$WORK/data" "$WORK/selftest" "$WORK" || status=1
# The checks leave a fresh snapshot for the bundle to show.
DECAL_SAVER_FOLDER="$WORK/saver-fixture" DECAL_SAVER_EXPECT="Fixture Song" \
    "$WORK/saverload" "$WORK/Decal Now Playing.saver" ${DECAL_SNAPSHOT_DIR:+"$DECAL_SNAPSHOT_DIR/saver-bundle.png"} || status=1
exit $status
