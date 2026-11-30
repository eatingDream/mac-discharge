# Security Policy

## Privilege Separation & IPC Authorization

MacDischarge separates privileges into two strict tiers:

- **Root daemon (`/usr/local/libexec/mac-discharge-daemon`)**: Exclusive holder of `AppleSMC` write access and `SleepGuard` (`SleepDisabled`) recovery snapshots. Initial installation requires explicit administrator authorization (`./scripts/install.sh`); subsequent upgrades run via `CDHash`-authorized IPC `apply_upgrade` with zero client-controlled URLs or paths.
- **Verified GitHub Release Upgrades (`ReleaseUpdater` & `DaemonSelfUpdater`)**:
  - Toggleable background auto-update: `MacDischarge.app` checks GitHub Releases periodically (`Auto Update` toggle in Settings, enabled by default) and triggers `apply_upgrade` over `CDHash`-authenticated IPC (`mac-discharge upgrade --yes` uses the same zero-sudo IPC path, falling back to `sudo` only when bootstrapping from pre-`v2.4.0` or when the daemon is offline).
  - Origin-pinned & anti-downgrade: hardcoded `eatingDream/mac-discharge` release endpoint (no client or env-var URL overrides), `URLSessionConfiguration.ephemeral`, full X.509 TLS verification, HTTPS-only redirect pinning to `api.github.com`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com`, plus strict SemVer (`^v([0-9]+)\.([0-9]+)\.([0-9]+)$`) refusal of downgrades and same-version reinstalls.
  - Descriptor-pinned atomic staging: downloads into a `root:wheel` `0700` staging directory inside `/Library/Application Support/MacDischarge`, rejects symlinks, hardlinks, special files, absolute paths, and `..` traversal, extracts with `--no-same-owner --no-same-permissions`, verifies `codesign --verify --deep --strict` and extracts SHA-256 `CDHash`es inside `0700` staging before touching live files, and swaps user/system targets via `O_NOFOLLOW` directory descriptors and `prepare_upgrade` state handoff.
- **Unprivileged frontends (`~/Applications/MacDischarge.app`, `~/.local/bin/mac-discharge`)**: Run strictly as the logged-in user with zero `IOKit.framework` or `smc_open` linkage.
- **Hardened Unix Domain Socket (`/var/run/mac-discharge.sock`)**:
  - Created under `umask(0o177)` before `chown(0, 20)` and `chmod(0o660)` (`root:staff`).
  - Clients verify server identity via `getpeereid(fd)` (`uid == 0`) immediately after `connect()`.
  - The daemon verifies peer UID against `root` (`uid == 0`) or the active `/dev/console` user (`uid >= 500`, re-checked post-read).
  - Mutating commands (`set_mode`, `set_enabled`, `toggle`, `set_config`, `force_discharge`, `force_recharge`, `apply_upgrade`) additionally verify the caller's kernel `LOCAL_PEERTOKEN` (`audit_token_t`) via `SecCodeCopyGuestWithAttributes` against SHA-256 `CDHash` entries in root-owned `/Library/Application Support/MacDischarge/allowed_clients.json` (`root:wheel`, `0644`).
  - Lifecycle commands (`prepare_upgrade`, `restore_and_stop`) require `uid == 0`, and unknown IPC commands are denied by default.

## Hardware & Thermal Fail-Safe Guarantees

- **Thermal Cutoff (`45 °C` / `41 °C` hysteresis)**: Reads `AppleSmartBatteryPack` temperature (`0.01 °C`) and `ProcessInfo.thermalState`. Immediately restores AC (`CHIE=0x00`) and releases self-owned `SleepGuard` on `>= 45.0 °C`, `.critical` thermal state, or clamshell `.serious`, requiring `<= 41.0 °C` and `.nominal`/`.fair` before re-enabling.
- **Fail-Closed Sensor Handling**: Missing, stale, or out-of-range (`10.0–85.0 °C`) temperature readings and unreadable battery percentages immediately exit active AC-blocking or charge-inhibit states. `BUIC` is cross-checked against `AppleSmartBattery.CurrentCapacity` to prevent false `0%` triggers.
- **Non-Clobbering `SleepGuard`**: Records whether `SleepDisabled` was already set externally (e.g., by `Clam Guard`) before `acquire()`, never clears externally owned `SleepDisabled`, and never force-writes `1` if externally cleared mid-session (restoring AC safely instead).

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities involving privilege escalation, IPC authorization, or hardware power safety.

Instead, report vulnerabilities privately through GitHub Security Advisories on the repository. Include:

1. Affected macOS version, Mac model, and `mac-discharge version` output.
2. Reproduction steps and expected vs. actual behavior.
3. Relevant sanitized logs from `/var/log/mac-discharge.log`.
