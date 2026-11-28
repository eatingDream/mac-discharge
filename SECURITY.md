# Security Policy

## Privilege Separation & IPC Authorization

MacDischarge separates privileges into two strict tiers:

- **Root daemon (`/usr/local/libexec/mac-discharge-daemon`)**: Exclusive holder of `AppleSMC` write access and `SleepGuard` (`SleepDisabled`) recovery snapshots. Managed solely via explicit `sudo` / `./scripts/install.sh`, `./scripts/uninstall.sh`, or user-triggered `mac-discharge upgrade` / Menu Bar **Upgrade…** prompts (zero background auto-updater daemon or polling).
- **Verified GitHub Release Upgrades (`ReleaseUpdater`)**:
  - Zero background polling: update checks run only on explicit `mac-discharge upgrade`, `SettingsView` open (`12h` throttle), or clicking **Check**.
  - Origin-pinned & anti-downgrade: hardcoded `eatingDream/mac-discharge` release endpoint (no env-var overrides), `URLSessionConfiguration.ephemeral`, HTTPS-only redirect pinning to `api.github.com`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com`, plus strict SemVer (`^v([0-9]+)\.([0-9]+)\.([0-9]+)$`) refusal of downgrades and same-version reinstalls.
  - TOCTOU-proof & tar-slip-proof staging: user-space staging verifies `CryptoKit.SHA256` and rejects symlinks, hardlinks, special files, absolute paths, and `..` traversal; the privileged phase (`sudo` / `osascript` admin prompt) copies into a `root:wheel` `0700` staging directory, re-computes `shasum -a 256` and `tar -tvzf` / `tar -tzf` as `root`, and extracts with `--no-same-owner --no-same-permissions` before invoking `install.sh`.
- **Unprivileged frontends (`~/Applications/MacDischarge.app`, `~/.local/bin/mac-discharge`)**: Run strictly as the logged-in user with zero `IOKit.framework` or `smc_open` linkage.
- **Hardened Unix Domain Socket (`/var/run/mac-discharge.sock`)**:
  - Created under `umask(0o177)` before `chown(0, 20)` and `chmod(0o660)` (`root:staff`).
  - Clients verify server identity via `getpeereid(fd)` (`uid == 0`) immediately after `connect()`.
  - The daemon verifies peer UID against `root` (`uid == 0`) or the active `/dev/console` user (`uid >= 500`, re-checked post-read).
  - Mutating commands (`set_mode`, `set_enabled`, `toggle`, `set_config`, `force_discharge`, `force_recharge`) additionally verify the caller's kernel `LOCAL_PEERTOKEN` (`audit_token_t`) via `SecCodeCopyGuestWithAttributes` against SHA-256 `CDHash` entries in root-owned `/Library/Application Support/MacDischarge/allowed_clients.json` (`root:wheel`, `0644`).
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
