<div align="center">

<img src="assets/logo.svg" alt="MacDischarge" width="76" height="76">

# MacDischarge

**Precision battery discharge, range cycling, and charge limits for Apple Silicon MacBooks.**

Native Swift + C utility with a privilege-separated root SMC daemon, `CDHash`-verified IPC, hardware thermal cutoff, and an adaptive menu bar panel.

**English** | [简体中文](README.zh-CN.md) · [AI Guide](docs/ai-guide.md) · [`llms.txt`](llms.txt) · [Security](SECURITY.md)

[![CI](https://github.com/eatingDream/mac-discharge/actions/workflows/ci.yml/badge.svg)](https://github.com/eatingDream/mac-discharge/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/eatingDream/mac-discharge?color=12151E)](https://github.com/eatingDream/mac-discharge/releases/latest)
![macOS](https://img.shields.io/badge/macOS-13%2B%20%7C%2027%20Verified-12151E?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-12151E?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-12151E?logo=swift&logoColor=white)
[![License: MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-12151E)](LICENSE)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-discharge-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/mac-discharge-light.png">
  <img src="docs/images/mac-discharge-dark.png" alt="MacDischarge Menu Bar Panel" width="348">
</picture>

</div>

## What It Is / What It Is Not

- **What it is**: A lightweight, zero-dependency Swift + C menu bar app, CLI, and root SMC daemon for controlled AC-blocked battery discharging, `[min% ~ max%]` cycling, and normal-mode charge capping (`50–100%`) on Apple Silicon MacBooks.
- **What it is not**: Not a fan controller, CPU throttler, brightness tool, or Electron wrapper. It has zero Python or third-party dependencies and coexists cleanly with `Clam Guard` and read-only SMC monitors.

## Features

| | |
| :--- | :--- |
| **Strict Privilege Separation** | Only `/usr/local/libexec/mac-discharge-daemon` accesses `AppleSMC` and `SleepGuard`; `MacDischarge.app` and `mac-discharge` link zero `IOKit.framework` or `smc_open` symbols. |
| **`LOCAL_PEERTOKEN` + `CDHash` Auth** | Mutating Unix socket commands verify kernel `audit_token_t` and SHA-256 `CDHash` against root-owned `allowed_clients.json`, preventing unapproved local client tampering. |
| **3-Mode Control & Adaptive Bar** | Independent **Active** control switch plus **Range Cycle** (`min 10–80%`, `max 30–100%`, gap `>= 20%`) with **Discharge Now** / **Recharge Now** quick actions, **Charge Limit** (`50–100%`, default `95%`), and **Full 100%**, paired with a draggable battery range bar on the main popover and fine-grained threshold steppers + **Keep Awake Closed** in Settings. |
| **Live Telemetry & Battery Health** | Main popover surfaces live battery/adapter/load wattage, USB-C PD contract, remaining time, SMC/SleepGuard status, battery temperature (`°C`), and a 36-sample wattage trend chart; Settings surfaces **System Health** (`NominalChargeCapacity`), **True Health** (`AppleRawMaxCapacity`), and cycle count. |
| **Hardware Thermal Cutoff** | Monitors `AppleSmartBatteryPack` temperature (`0.01 °C`) and `ProcessInfo.thermalState`; restores AC immediately at `>= 45 °C`, `.critical`, or clamshell `.serious`, unlocking only at `<= 41 °C`. |
| **`<0.03%` Event-Driven Idle Overhead** | Driven by `IOPSNotification`, `IORegisterForSystemPower`, and coalesced timers (`30s` idle / `5s` active / `2s` near floor) with cached SMC `KEYINFO` and USB-PD lookups. |
| **`Clam Guard` Coexistence** | Non-clobbering `SleepGuard` tracks external `SleepDisabled` ownership and surfaces live active, standby, and external state in the CLI and menu bar—never overriding `Clam Guard` on release or forcing sleep settings back on mid-session external clear. |

## Compatibility

**Hardware**: Apple Silicon MacBooks only (**M1 / M2 / M3 / M4 / M5**, `arm64`).  
Intel Macs (`x86_64`, including T2 models) and desktop Macs without an internal battery (Mac mini, Mac Studio, iMac, Mac Pro) are **not supported** — `mac-discharge` relies on Apple Silicon `AppleSMC` control keys (`CHIE`/`CH0I`/`CH0J`, `CH0C`/`CH0B`/`CHTE`), little-endian SMC telemetry, and USB-C PD IOKit services.

| macOS Version | Architecture | Status | Notes |
| :--- | :--- | :--- | :--- |
| **macOS 27 (Golden Gate)** | Apple Silicon (`arm64`) | **Verified on live hardware** (`27.2.1`) | Live-tested on M1 Pro (`CHIE` AC blocking, USB-C PD telemetry, unified menu bar UI, `26/26` tests + `MAC_DISCHARGE_LIVE_HW=1 ./scripts/test.sh`). On firmware where `CH0C`/`CH0B`/`CHTE` are gated, ceiling control automatically uses `CHIE` cycling / cap-hold. |
| **macOS 15 (Sequoia)** | Apple Silicon (`arm64`) | **CI-verified & API/ABI compatible** | Compiled and unit-tested in GitHub Actions (`macos-15`); AppleSMC key set matches. |
| **macOS 13 (Ventura) – macOS 14 (Sonoma), macOS 26 (Tahoe)** | Apple Silicon (`arm64`) | **Compatible (API & AppleSMC ABI)** | Deployment target is `macOS 13.0` (`minos 13.0`); runtime probes both legacy (`CH0I`/`CH0J`, `CH0B`/`CH0C`) and Tahoe+ (`CHIE`, 4-byte `CHTE`) keys. macOS 14+ uses 120 Hz `CADisplayLink` panel glide; macOS 13 uses a 60 Hz fallback timer. *(Not live-tested on physical hardware for these releases — community reports welcome.)* |
| **macOS 12 (Monterey) & earlier** | Any | **Unsupported** | Below `macOS 13.0` deployment target (`NSHostingController.sizingOptions` required); OS is EOL. |
| **Any macOS** | Intel (`x86_64` / T2) | **Unsupported** | Different SMC key model (`BCLM`), big-endian SMC numeric layout, and no Apple Silicon USB-C PD transport. |

## Quick Start

Requires an Apple Silicon MacBook (`arm64`) running macOS 13+.

### Option A: Prebuilt Release (recommended)

No Xcode or compiler required. Download the latest `arm64` archive from [GitHub Releases](https://github.com/eatingDream/mac-discharge/releases/latest) (contains `MacDischarge.app`, `bin/{mac-discharge,mac-discharge-daemon}`, and `scripts/{install,uninstall}.sh`) and run the installer:

```sh
# 1. Fetch the latest arm64 release tarball (e.g. mac-discharge-v2.5.2-macos-arm64.tar.gz)
TAG="$(basename "$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/eatingDream/mac-discharge/releases/latest)")"
curl -fLO "https://github.com/eatingDream/mac-discharge/releases/download/${TAG}/mac-discharge-${TAG}-macos-arm64.tar.gz"

# 2. Extract into a dedicated folder (archive entries sit at tarball root) and install
mkdir -p mac-discharge && tar -xzf "mac-discharge-${TAG}-macos-arm64.tar.gz" -C mac-discharge
cd mac-discharge && ./scripts/install.sh
```

> If you downloaded the tarball with a browser instead of `curl`, clear the quarantine attribute first (`xattr -dr com.apple.quarantine mac-discharge`) because release artifacts are ad-hoc signed (`install.sh` runs `codesign --verify --strict` before touching system files).

### Option B: Build from Source

Requires Xcode Command Line Tools (`swift`, `clang`):

```sh
# 1. Run deterministic unit tests
./scripts/test.sh

# 2. Build signed arm64 release bundle + verify decoupling and binary invariants
./scripts/build.sh

# 3. Install root daemon, CDHash allowlist, ~/Applications/MacDischarge.app, and CLI
./scripts/install.sh
```

Common CLI commands (`~/.local/bin/mac-discharge`):

```sh
mac-discharge status [--json] [--lang auto|zh|en]          # Telemetry, thermal, PD & daemon state
mac-discharge on --min 20 --max 80 [--clamshell-keep-awake on] # Enter Range Control & block AC
mac-discharge mode normal --normal-max 95                   # Switch to Normal Charge with 95% cap
mac-discharge discharge                                     # Force discharge inside active range
mac-discharge recharge                                      # Force recharge up to max ceiling
mac-discharge full-charge                                   # Temporary 100% charge (keeps saved cap)
mac-discharge off                                           # Restore normal AC & disable limits
mac-discharge upgrade [--check] [--yes] [--no-launch] [--json] # Zero-prompt verified GitHub Release upgrade
mac-discharge version                                       # Compare CLI & daemon handshake info
```

Menu Bar Settings includes an **Auto Update** toggle (enabled by default) that checks GitHub Releases in the background (`6h` cadence) and performs signature-verified, zero-prompt atomic upgrades + seamless state handoff via the authorized daemon.

## For AI Agents

> **Agent hint**: Read [`llms.txt`](llms.txt) and [`docs/ai-guide.md`](docs/ai-guide.md) for the complete CLI flag matrix, `PowerStatus` JSON schema, IPC v2 socket protocol, and AppleSMC key details. For repo conventions and test gates, see [`AGENTS.md`](AGENTS.md).

## Safety & Uninstall

- **Fail-closed hardware protection**: Unreadable battery readings, missing/out-of-range temperature sensors (`10–85 °C`), thermal cutoff (`>= 45 °C`), or `SleepGuard` failure immediately restore AC (`CHIE=0x00`) and release only self-owned sleep locks.
- **Installed layout**:
  - `/usr/local/libexec/mac-discharge-daemon` & `/Library/LaunchDaemons/com.macdischarge.daemon.plist` (root daemon)
  - `/Library/Application Support/MacDischarge/allowed_clients.json` (root-owned client `CDHash` allowlist)
  - `~/Applications/MacDischarge.app` & `~/.local/bin/mac-discharge` (unprivileged user frontends)
- **Verified removal**: `./scripts/uninstall.sh` sends `restore_and_stop` (with `mac-discharge-daemon --emergency-restore` fallback) before unloading `com.macdischarge.daemon` and removing all installed files:

```sh
./scripts/uninstall.sh
```

## Documentation & License

- [AI Agent Guide (`docs/ai-guide.md`)](docs/ai-guide.md) · [LLM Index (`llms.txt`)](llms.txt) · [Contributor Guide (`AGENTS.md`)](AGENTS.md)
- [Security Policy](SECURITY.md) · [Contributing Guide](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)
- Licensed under the [MITNC-1.0 License](LICENSE).
