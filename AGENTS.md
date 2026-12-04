# AGENTS.md

Guidance for AI coding agents working in `mac-discharge` (humans: [README.md](README.md) / [README.zh-CN.md](README.zh-CN.md); CLI, JSON, and IPC v2 reference: [docs/ai-guide.md](docs/ai-guide.md)).

## Build, Test & Security Gates (Apple Silicon `arm64`, macOS 13+)

```sh
bash -n scripts/*.sh
plutil -lint Sources/MenuBarApp/Info.plist
./scripts/test.sh
./scripts/build.sh
./scripts/check_sanitized.sh
```

Optional read-only live hardware check on a physical Apple Silicon MacBook:

```sh
MAC_DISCHARGE_LIVE_HW=1 ./scripts/test.sh
```

## Safety & Security Invariants

- **Strict privilege decoupling**: `mac-discharge` CLI and `MacDischarge.app` must NEVER link `IOKit.framework` or reference `smc_open` (`scripts/build.sh` verifies via `otool -L` and `nm -u`).
- **Fail-closed hardware safety**: Never leave AC blocked (`CHIE=0x00`) or `SleepDisabled=1` orphaned on unreadable battery %, invalid temperature sensors, thermal cutoff (`>= 45 °C` / `.critical` / clamshell `.serious`), or external sleep restoration.
- **Zero local path or secret leaks**: Keep `-file-prefix-map` / `-ffile-prefix-map` active in `scripts/build.sh` (`strings` check rejects `/Users/` and `/home/`) and keep `./scripts/check_sanitized.sh` clean.
