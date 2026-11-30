# MacDischarge — AI Agent Guide & Technical Reference

Complete operational reference for AI coding agents, automation scripts, and advanced users working with **MacDischarge** (`mac-discharge`). Human overview: [README.md](../README.md) | [README.zh-CN.md](../README.zh-CN.md).

## CLI Command & Flag Matrix

Global option: `--lang <auto|zh|en>` (or `MACDISCHARGE_LANG` env var). Exit codes: `0` success, `1` runtime/IPC/hardware error, `2` invalid CLI syntax or out-of-range arguments.

| Command | Arguments & Options | Behavior |
| :--- | :--- | :--- |
| `status` | `[--json]` | Return current telemetry, mode, phase, limits, thermal & daemon info |
| `mode` | `<managed\|normal> [--min 10-80] [--max 30-100] [--normal-max 50-100] [--clamshell-keep-awake [on\|off]] [--json]` | Idempotently switch between Range Control (`managed`) and Normal Charge (`normal`) |
| `discharge` | `[--json]` | Force AC-blocked discharge in `managed` mode (requires `batteryPercent > min`) |
| `recharge` | `[--json]` | Force AC recharge toward `max` in `managed` mode (requires `batteryPercent < max`) |
| `on` | `[--min 10-80] [--max 30-100] [--clamshell-keep-awake [on\|off]] [--json]` | Enter `managed` mode and block AC immediately (`max - min >= 20`) |
| `off` | `[--json]` | Disable AC block, charge inhibit, and normal cap (allow 100% charge) |
| `full-charge` | `[--json]` | Switch to `normal` mode with ceiling temporarily paused (preserves saved `normalMaxBatteryPercent`) |
| `toggle` | `[--json]` | Atomically toggle between `managed` and `normal` |
| `config` | `[--min 10-80] [--max 30-100] [--normal-max 50-100] [--clamshell-keep-awake <on\|off>] [--json]` | Update persisted bounds (`max - min >= 20`, `normal-max` `50..100`) |
| `upgrade` | `[--check] [--yes] [--no-launch] [--json]` | Check GitHub Releases (`eatingDream/mac-discharge`) or perform zero-prompt in-daemon atomic upgrade via IPC `apply_upgrade` (anti-downgrade, `CDHash`-verified; falls back to `sudo` only if daemon is offline or pre-`v2.4.0`) |
| `version` | *(none)* | Print CLI version, IPC API version, and live daemon handshake info |

## `PowerStatus` JSON Schema (`mac-discharge status --json`)

| Field | Type | Description |
| :--- | :--- | :--- |
| `apiVersion` | `Int` | IPC protocol version (`2`) |
| `daemonRunning` | `Bool` | Whether daemon answered |
| `daemonBuildId` / `daemonSourceHash` | `String` | Running daemon build identifier & source hash |
| `instanceId` / `stateRev` | `String` / `UInt64` | Optimistic concurrency token & monotonic state revision |
| `controlMode` | `"normal" \| "managed"` | Active top-level mode |
| `cyclePhase` | `"idle" \| "discharging" \| "recharging" \| "holding"` | Active phase inside `managed` mode |
| `blockRequested` / `pendingRestore` / `adapterBlocked` | `Bool` | Desired block state, unconfirmed restore retry flag, SMC read-back state |
| `adapterControlAvailable` / `adapterKey` / `adapterRawByte` | `Bool` / `String` / `UInt8` | Probed AC-block key (`CHIE`/`CH0I`/`CH0J`) and raw byte |
| `chargeInhibitAvailable` / `chargeInhibited` / `chargeInhibitKey` | `Bool` / `Bool` / `String` | Probed charge-inhibit key (`CH0C`/`CH0B`/`CHTE`) |
| `ceilingMode` | `"full" \| "passthrough" \| "cycle"` | Effective ceiling strategy |
| `batteryPercent` / `batteryTempC` | `Int` / `Double?` | Battery SoC (`-1` if unreadable) & pack temperature (`°C`, `nil` if invalid) |
| `physicallyPluggedIn` / `acPort` / `adapterProtocol` | `Bool` / `Int` / `String` | Multi-source plug state, USB-C port index, ASCII protocol (`"USB-C PD 3.0"`, `"Wireless"`, `"USB"`, `"AC"`) |
| `batteryWatts` / `adapterWatts` / `systemLoadWatts` | `Double` | Live signed battery flow, wall draw, and system load (`W`) |
| `adapterRatedWatts` / `adapterVoltageMV` / `adapterCurrentMA` | `Int` | Negotiated PD contract ratings |
| `minBatteryPercent` / `maxBatteryPercent` / `normalMaxBatteryPercent` | `Int` | Range bounds (`10..80`, `30..100`) and normal cap (`50..100`) |
| `normalCeilingEnabled` / `normalCeilingActive` / `controlOff` | `Bool` | Normal cap enabled flag, active cap state & explicit off flag |
| `cycleTransition` | `String?` | In-mode cycling transition (`"hit_floor"` / `"hit_ceiling"`) |
| `clamshellKeepAwake` / `sleepDisabledActive` / `sleepGuardHeldByUs` | `Bool` | Clamshell keep-awake preference, live `SleepDisabled`, and non-clobbering ownership |
| `autoRestoredReason` | `String?` | `"low_battery_floor"`, `"cold_boot_low_margin"`, `"battery_unreadable"`, `"thermal_safety"`, `"sleep_guard_failed"`, `"external_sleep_restored"` |

## IPC v2 Socket Protocol

- **Transport**: Unix domain stream socket at `/var/run/mac-discharge.sock`, created under `umask(0o177)` then `chown(0, 20)` + `chmod(0o660)` (`root:staff`).
- **Framing**: Newline-delimited JSON (`<= 64 KiB` per frame, `3s` read deadline, `30s` idle timeout for persistent keep-alive clients capped separately from one-shot CLI connections).
- **Mutual Peer Verification**:
  - **Client -> Daemon**: `IPCClient` checks `getpeereid(fd) == 0` (`uid == 0`) immediately after `connect()`.
  - **Daemon -> Client**: `IPCServer` validates `getpeereid` matches `root` (`uid == 0`) or the active `/dev/console` UID (`uid >= 500`, re-checked after reading the frame). Mutating commands (`set_mode`, `set_enabled`, `toggle`, `set_config`, `force_discharge`, `force_recharge`, `apply_upgrade`) additionally verify `LOCAL_PEERTOKEN` (`audit_token_t`) via `SecCodeCopyGuestWithAttributes` against SHA-256 `CDHash` entries in root-owned `/Library/Application Support/MacDischarge/allowed_clients.json`. `apply_upgrade` accepts zero client-supplied URLs or file paths (fetching only from pinned GitHub HTTPS hosts into a `root:wheel 0700` staging directory, verifying `codesign --verify --strict` before descriptor-pinned atomic swap + `prepare_upgrade` state handoff). Lifecycle commands (`prepare_upgrade`, `restore_and_stop`) are restricted to `uid == 0`.
- **Optimistic Concurrency & Errors**: Clients may send `expectedInstanceId` and `expectedStateRev` on mutating requests. Responses return `ok`, optional `errorCode` (`String?`), fallback `error` (`String?`), `handshake`, and `status`.

## AppleSMC & IOKit Key Matrix (Apple Silicon `arm64`)

| Function | Primary Keys / Nodes | Semantics & Notes |
| :--- | :--- | :--- |
| **AC Input Block** | `CHIE` (`0x08` block / `0x00` allow), `CH0I` (`0x01`), `CH0J` (`0x01`) | Probed once on `smc_open()` with strict read-back verification |
| **Charge Inhibit** | `CH0C` (`0x01`), `CH0B` (`0x02`), `CHTE` (1B or 4B LE `0x01000000`) | Used for passthrough cap when unlocked; auto-falls back to `CHIE` cycling when gated (e.g. macOS 26/27) |
| **Battery SoC** | `BUIC` (`uint8_t`) cross-checked with `AppleSmartBattery.CurrentCapacity` | Prevents false `0%` floor triggers if `BUIC` desyncs from `CurrentCapacity` |
| **Temperature** | `AppleSmartBatteryPack.BatteryData.Temperature` / `VirtualTemperature` (`0.01 °C`) | Sanity-checked (`10.0–85.0 °C`); trips `thermal_safety` at `>= 45.0 °C` with `<= 41.0 °C` hysteresis lockout |
| **Telemetry** | `B0AC`/`B0AV` (LE), `PDTR`/`PSTR` (LE `flt`), `AC-W`/`ACFP`, `IOPortTransportComponentCCUSBPDSOP` | `SMC_CMD_READ_KEYINFO` cached per connection (`<= 32` keys); USB-PD SOP cached by `(plugged, acPort)` |

## Build & Install From Source

```sh
./scripts/test.sh
./scripts/build.sh
./scripts/install.sh
```
