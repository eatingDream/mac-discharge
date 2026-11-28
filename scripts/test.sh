#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEVELOPER_DIR_PATH="$(xcode-select -p 2>/dev/null || true)"

if [[ "$DEVELOPER_DIR_PATH" == /Library/Developer/CommandLineTools* ]]; then
    exec swift test \
        --package-path "$ROOT_DIR" \
        --build-system native \
        --disable-xctest \
        --enable-swift-testing \
        -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
        "$@"
else
    exec swift test --package-path "$ROOT_DIR" "$@"
fi
