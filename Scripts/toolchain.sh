# Sourced by the other scripts (after they cd to the project folder): picks a Swift toolchain that works.
#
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
