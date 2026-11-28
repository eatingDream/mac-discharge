# Contributing to MacDischarge

Thank you for your interest in contributing to MacDischarge.

## Prerequisites

- Apple Silicon Mac (`arm64`) running macOS 13+
- Xcode Command Line Tools (`swift`, `clang`, `codesign`, `plutil`, `iconutil`)
- Zero third-party Swift/C/Rust/Python dependencies required

## Local Development & Verification

```sh
# Run deterministic unit tests (no hardware mutation)
./scripts/test.sh

# Build signed arm64 release artifacts and run binary invariant checks
./scripts/build.sh

# Validate shell scripts, Info.plist, and sanitization guard
bash -n scripts/*.sh
plutil -lint Sources/MenuBarApp/Info.plist
./scripts/check_sanitized.sh
```

To run the optional read-only AppleSMC hardware probe on your local MacBook without mutating hardware state:

```sh
MAC_DISCHARGE_LIVE_HW=1 ./scripts/test.sh
```

## Engineering Guidelines

- **Zero external dependencies**: Keep `Package.swift` free of third-party packages, Rust, or Python.
- **Strict privilege decoupling**: Never link `IOKit.framework` or reference `smc_open` from `Sources/IPCProtocol`, `Sources/CLI`, or `Sources/MenuBarApp` (`./scripts/build.sh` verifies this via `otool -L` and `nm -u`).
- **Hardware safety**: Any change to SMC write paths, thermal cutoff (`45°C`/`41°C`), `SleepGuard` non-clobbering ownership, or `WatchdogLogic` must preserve read-back verification and fail-closed restore behavior, with deterministic tests in `Tests/WatchdogCoreTests/`.
- **Bilingual UI & error codes**: Keep user-facing UI, CLI messages, and `IPCErrorCode` translations paired in English and Simplified Chinese with zero raw CJK strings leaking into English mode.
- **Privacy & sanitization**: Never commit personal paths, hostnames, tokens, or machine-specific state files (`./scripts/check_sanitized.sh` must pass).
