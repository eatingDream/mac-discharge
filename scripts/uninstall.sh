#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON_LABEL="com.macdischarge.daemon"
DAEMON_PLIST="/Library/LaunchDaemons/${DAEMON_LABEL}.plist"
DAEMON_DST="/usr/local/libexec/mac-discharge-daemon"
SUPPORT_DIR="/Library/Application Support/MacDischarge"
SOCKET_PATH="/var/run/mac-discharge.sock"

# Re-exec via sudo when invoked unprivileged
if [[ "$(id -u)" -ne 0 ]]; then
    exec sudo "$0" "$@"
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
    TARGET_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
fi
if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" && "$TARGET_USER" != "loginwindow" ]]; then
    TARGET_UID="$(id -u "$TARGET_USER" 2>/dev/null || true)"
    TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2; exit}')"
else
    TARGET_UID=""
    TARGET_HOME=""
fi

# 1. Stop Menu Bar app and any legacy user LaunchAgents
if [[ "$TARGET_UID" =~ ^[0-9]+$ && "$TARGET_UID" -ge 500 ]]; then
    launchctl bootout "gui/$TARGET_UID/com.macdischarge.menubar" 2>/dev/null || true
    launchctl bootout "gui/$TARGET_UID/com.macdischarge.updater" 2>/dev/null || true
    pkill -u "$TARGET_UID" -x MacDischarge 2>/dev/null || true
fi

# 2. Restore AC power & SleepGuard BEFORE removing daemon/files
RESTORED=0
if [[ -S "$SOCKET_PATH" ]] && command -v nc >/dev/null 2>&1; then
    RESP="$(printf '{"command":"restore_and_stop"}\n' | nc -U -w 5 "$SOCKET_PATH" 2>/dev/null || true)"
    if [[ "$RESP" == *'"ok":true'* ]]; then
        RESTORED=1
    fi
fi

# Unload legacy and current LaunchDaemons
launchctl bootout "system/com.macdischarge.daemon-updater" 2>/dev/null || true
launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true
for _ in $(seq 1 40); do
    if ! launchctl print "system/$DAEMON_LABEL" >/dev/null 2>&1; then
        break
    fi
    sleep 0.1
done

if [[ "$RESTORED" -ne 1 && -x "$DAEMON_DST" ]]; then
    if "$DAEMON_DST" --emergency-restore; then
        RESTORED=1
    else
        echo "Warning: --emergency-restore reported an error; continuing cleanup." >&2
    fi
fi

# 3. Remove root daemon, LaunchDaemons, support files, socket, and legacy remnants
rm -f "$DAEMON_PLIST" \
      /Library/LaunchDaemons/com.macdischarge.daemon-updater.plist \
      "$DAEMON_DST" \
      /usr/local/libexec/mac-discharge-ops \
      /usr/local/libexec/mac-discharge-admin \
      "$SOCKET_PATH" \
      /var/run/mac-discharge-admin.lock \
      /var/log/mac-discharge.log \
      /var/log/mac-discharge-updater.log
rm -rf "$SUPPORT_DIR"

# 4. Remove user-space Menu Bar app, CLI, LaunchAgents, and state
if [[ -n "$TARGET_HOME" && -d "$TARGET_HOME" && ! -L "$TARGET_HOME" && "$TARGET_HOME" == /Users/* ]]; then
    rm -f "$TARGET_HOME/.local/bin/mac-discharge" \
          "$TARGET_HOME/.local/libexec/mac-discharge-ops" \
          "$TARGET_HOME/Library/LaunchAgents/com.macdischarge.menubar.plist" \
          "$TARGET_HOME/Library/LaunchAgents/com.macdischarge.updater.plist"
    rm -rf "$TARGET_HOME/Applications/MacDischarge.app" \
           "$TARGET_HOME/.local/state/mac-discharge"
fi

echo "Uninstalled MacDischarge (hardware restore verified=${RESTORED})."
