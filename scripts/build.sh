#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -m)" != "arm64" && "${MAC_DISCHARGE_CROSS_BUILD:-0}" != "1" ]]; then
    echo "Error: mac-discharge requires Apple Silicon (arm64); Intel Macs (x86_64) are unsupported." >&2
    exit 1
fi

if [[ $# -ne 0 ]]; then
    echo "Usage: $0" >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
BIN_OUT="$BUILD_DIR/bin"
APP_BUNDLE="$BUILD_DIR/MacDischarge.app"
APP_MACOS="$APP_BUNDLE/Contents/MacOS"
APP_RES="$APP_BUNDLE/Contents/Resources"
ICON_CACHE="$BUILD_DIR/AppIcon.icns"

STAGE_ICONSET=""
ICON_TMP=""
cleanup() {
    if [[ -n "$STAGE_ICONSET" && -d "$STAGE_ICONSET" ]]; then
        rm -rf "$STAGE_ICONSET" || true
    fi
    if [[ -n "$ICON_TMP" && -f "$ICON_TMP" ]]; then
        rm -f "$ICON_TMP" || true
    fi
}
trap cleanup EXIT

mkdir -p "$BIN_OUT" "$APP_MACOS" "$APP_RES"

export MACOSX_DEPLOYMENT_TARGET=13.0
SWIFT_BUILD_SYS_ARGS=()
if [[ "$(xcode-select -p 2>/dev/null || true)" == /Library/Developer/CommandLineTools* ]]; then
    SWIFT_BUILD_SYS_ARGS+=(--build-system native)
fi

SWIFT_ARGS=(
    -c release
    --arch arm64
    ${SWIFT_BUILD_SYS_ARGS[@]+"${SWIFT_BUILD_SYS_ARGS[@]}"}
    -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=."
    -Xswiftc -debug-prefix-map -Xswiftc "$ROOT_DIR=."
    -Xcc "-ffile-prefix-map=$ROOT_DIR=."
    -Xcc "-fdebug-prefix-map=$ROOT_DIR=."
)

swift build --package-path "$ROOT_DIR" "${SWIFT_ARGS[@]}"
SWIFT_BIN_DIR="$(swift build --package-path "$ROOT_DIR" --arch arm64 -c release ${SWIFT_BUILD_SYS_ARGS[@]+"${SWIFT_BUILD_SYS_ARGS[@]}"} --show-bin-path)"
if [[ ! -d "$SWIFT_BIN_DIR" ]]; then
    SWIFT_BIN_DIR="$ROOT_DIR/.build/release"
fi

for bin_name in MacDischarge mac-discharge mac-discharge-daemon; do
    if [[ ! -x "$SWIFT_BIN_DIR/$bin_name" ]]; then
        echo "Error: expected release binary not found at $SWIFT_BIN_DIR/$bin_name" >&2
        exit 1
    fi
done

if [[ ! -f "$ICON_CACHE" || "$ROOT_DIR/scripts/gen-icon.swift" -nt "$ICON_CACHE" ]]; then
    STAGE_ICONSET="$(mktemp -d "$BUILD_DIR/.AppIcon.iconset.XXXXXX")"
    swift "$ROOT_DIR/scripts/gen-icon.swift" "$STAGE_ICONSET"
    mv "$STAGE_ICONSET" "${STAGE_ICONSET}.iconset"
    STAGE_ICONSET="${STAGE_ICONSET}.iconset"
    ICON_TMP="$BUILD_DIR/.AppIcon.tmp.$$.icns"
    iconutil -c icns "$STAGE_ICONSET" -o "$ICON_TMP"
    mv -f "$ICON_TMP" "$ICON_CACHE"
fi

install -m 0755 "$SWIFT_BIN_DIR/MacDischarge" "$APP_MACOS/MacDischarge"
install -m 0644 "$ROOT_DIR/Sources/MenuBarApp/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
install -m 0644 "$ICON_CACHE" "$APP_RES/AppIcon.icns"
install -m 0755 "$SWIFT_BIN_DIR/mac-discharge" "$BIN_OUT/mac-discharge"
install -m 0755 "$SWIFT_BIN_DIR/mac-discharge-daemon" "$BIN_OUT/mac-discharge-daemon"

# Ad-hoc sign bundle and standalone CLI/daemon binaries
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null
codesign --force --sign - "$BIN_OUT/mac-discharge" >/dev/null
codesign --force --sign - "$BIN_OUT/mac-discharge-daemon" >/dev/null

codesign --verify --deep --strict "$APP_BUNDLE" >/dev/null
codesign --verify --strict "$BIN_OUT/mac-discharge" "$BIN_OUT/mac-discharge-daemon" >/dev/null

# Privilege decoupling checks on unprivileged frontends
if otool -L "$BIN_OUT/mac-discharge" "$APP_MACOS/MacDischarge" | grep -q "IOKit.framework"; then
    echo "Error: decoupling check failed (IOKit.framework linked into frontend)" >&2
    exit 1
fi
if nm -u "$BIN_OUT/mac-discharge" "$APP_MACOS/MacDischarge" 2>/dev/null | grep -qE '_?smc_open'; then
    echo "Error: decoupling check failed (smc_open referenced in frontend)" >&2
    exit 1
fi

# Architecture, deployment target (minos 13.0), and local-path leak checks
for bin in "$APP_MACOS/MacDischarge" "$BIN_OUT/mac-discharge" "$BIN_OUT/mac-discharge-daemon"; do
    file "$bin" | grep -q "Mach-O 64-bit executable arm64" || {
        echo "Error: arm64 Mach-O check failed for $bin" >&2
        exit 1
    }
    otool -l "$bin" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos 13\.0/{ok=1} END{exit(ok?0:1)}' || {
        echo "Error: LC_BUILD_VERSION minos 13.0 check failed for $bin" >&2
        exit 1
    }
    if strings "$bin" | grep -qE '(/Users/|/home/)'; then
        echo "Error: local user path leaked into $bin" >&2
        exit 1
    fi
done

echo "Built arm64 release artifacts in $BUILD_DIR (App + bin/{mac-discharge,mac-discharge-daemon})"
