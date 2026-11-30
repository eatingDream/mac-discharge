# AGENTS.md

Guidance for AI coding agents and contributors working in `mac-discharge`. Humans: see [README.md](README.md) or [README.zh-CN.md](README.zh-CN.md). Full CLI, JSON, and IPC v2 reference: [docs/ai-guide.md](docs/ai-guide.md).

## Architecture

- `Package.swift` — SwiftPM manifest (`swift-tools-version: 5.9`, `platforms: [.macOS(.v13)]`) with zero external package dependencies.
- `Sources/CSMCBridge/` — C IOKit/AppleSMC bridge (`smc_bridge.c`, `include/smc_bridge.h`) with keyinfo caching, single-open key probing, USB-PD SOP caching, `AppleSmartBatteryPack` temperature reads (`0.01 °C`), `IOPSNotification`, and `IORegisterForSystemPower`.
- `Sources/IPCProtocol/` — Pure `Foundation` + `Darwin` IPC v2 wire models (`Models.swift`), `IPCClient.swift` (verifies root peer UID via `getpeereid`), and localized error-code formatting (`EN`/`ZH`).
- `Sources/WatchdogCore/` — Core daemon logic: `SMCController.swift`, `SleepGuard.swift` (non-clobbering `SleepDisabled` guard), `WatchdogLogic.swift` (range cycling, normal ceiling, thermal cutoff), `PeerAuthorizer.swift` (`LOCAL_PEERTOKEN` + SHA-256 `CDHash` allowlist), `DaemonSelfUpdater.swift` (descriptor-pinned zero-prompt atomic self-upgrade), and `IPCServer.swift`.
- `Sources/Daemon/` — Slim root daemon executable (`main.swift`) parked on `dispatchMain()` with GCD signal sources (`SIGTERM`/`SIGINT`/`SIGHUP`) and adaptive coalesced timers.
- `Sources/CLI/` — Unprivileged `mac-discharge` CLI (`main.swift`), linking `IPCProtocol` only (zero `IOKit`).
- `Sources/MenuBarApp/` — Unprivileged `MacDischarge.app` SwiftUI/AppKit menu bar app, linking `IPCProtocol` only (zero `IOKit`).
- `Tests/WatchdogCoreTests/` — Deterministic `XCTest` / Swift Testing suite (`WatchdogTests.swift`); read-only live hardware probe is gated behind `MAC_DISCHARGE_LIVE_HW=1`.
- `scripts/` — `build.sh`, `test.sh`, `install.sh`, `uninstall.sh`, `gen-icon.swift`, and `check_sanitized.sh`.

## Build, Test & Security Gates

Run before every commit or PR (Apple Silicon `arm64`, macOS 13+):

```sh
bash -n scripts/*.sh
plutil -lint Sources/MenuBarApp/Info.plist
./scripts/test.sh
./scripts/build.sh
./scripts/check_sanitized.sh
```

Optional read-only live hardware test on a physical Apple Silicon MacBook:

```sh
MAC_DISCHARGE_LIVE_HW=1 ./scripts/test.sh
```

## Invariants

- **Strict privilege decoupling**: `mac-discharge` and `MacDischarge` must NEVER link `IOKit.framework` or reference `smc_open` (`scripts/build.sh` enforces this with `otool -L` and `nm -u`).
- **Fail-closed safety**: Never leave AC blocked (`CHIE=0x00`) or `SleepDisabled=1` orphaned on unreadable battery %, invalid temperature sensors, thermal cutoff (`>= 45 °C` / `.critical` / clamshell `.serious`), or external sleep restoration.
- **Zero local path leaks**: `scripts/build.sh` passes `-file-prefix-map` / `-ffile-prefix-map` and verifies `strings` contains zero `/Users/` or `/home/` paths.
- **Sanitization**: Never commit personal paths, tokens, emails, or machine-specific state (`./scripts/check_sanitized.sh` must exit 0).
