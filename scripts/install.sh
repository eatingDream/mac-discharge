#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -m)" != "arm64" ]]; then
    echo "Error: mac-discharge requires Apple Silicon (arm64); Intel Macs (x86_64) are unsupported." >&2
    exit 1
fi

NO_LAUNCH=0
for arg in "$@"; do
    case "$arg" in
        --no-launch) NO_LAUNCH=1 ;;
        -h|--help)
            echo "Usage: $0 [--no-launch]"
            exit 0
            ;;
        *)
            echo "Error: unknown option '$arg'" >&2
            exit 2
            ;;
    esac
done

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON_LABEL="com.macdischarge.daemon"
DAEMON_PLIST="/Library/LaunchDaemons/${DAEMON_LABEL}.plist"
DAEMON_DST="/usr/local/libexec/mac-discharge-daemon"
SUPPORT_DIR="/Library/Application Support/MacDischarge"
ALLOWLIST_PATH="$SUPPORT_DIR/allowed_clients.json"
SOCKET_PATH="/var/run/mac-discharge.sock"

check_root_dir() {
    local dir="$1" forbid_group="${2:-0}"
    [[ ! -L "$dir" ]] || { echo "Error: invalid symlink $dir" >&2; exit 1; }
    [[ -e "$dir" ]] || return 0
    [[ -d "$dir" ]] || { echo "Error: not a directory $dir" >&2; exit 1; }
    [[ "$(stat -f '%u' "$dir")" -eq 0 ]] || { echo "Error: non-root directory $dir" >&2; exit 1; }
    local mode
    mode=$((8#$(stat -f '%Lp' "$dir")))
    (( (mode & 002) == 0 )) || { echo "Error: world-writable directory $dir" >&2; exit 1; }
    if [[ "$forbid_group" -eq 1 ]]; then
        (( (mode & 020) == 0 )) || { echo "Error: group-writable directory $dir" >&2; exit 1; }
    fi
}

resolve_artifact_root() {
    if [[ -d "$ROOT_DIR/build/MacDischarge.app" && -x "$ROOT_DIR/build/bin/mac-discharge" && -x "$ROOT_DIR/build/bin/mac-discharge-daemon" ]]; then
        ARTIFACT_APP="$ROOT_DIR/build/MacDischarge.app"
        ARTIFACT_CLI="$ROOT_DIR/build/bin/mac-discharge"
        ARTIFACT_DAEMON="$ROOT_DIR/build/bin/mac-discharge-daemon"
        return 0
    fi
    if [[ -d "$ROOT_DIR/MacDischarge.app" && -x "$ROOT_DIR/bin/mac-discharge" && -x "$ROOT_DIR/bin/mac-discharge-daemon" ]]; then
        ARTIFACT_APP="$ROOT_DIR/MacDischarge.app"
        ARTIFACT_CLI="$ROOT_DIR/bin/mac-discharge"
        ARTIFACT_DAEMON="$ROOT_DIR/bin/mac-discharge-daemon"
        return 0
    fi
    return 1
}

# Re-exec via sudo when invoked unprivileged; build first as user if needed.
if [[ "$(id -u)" -ne 0 ]]; then
    if ! resolve_artifact_root; then
        if [[ -f "$ROOT_DIR/Package.swift" ]]; then
            "$ROOT_DIR/scripts/build.sh"
        else
            echo "Error: prebuilt release artifacts not found and no Package.swift to build from." >&2
            exit 1
        fi
    fi
    exec sudo "$0" "$@"
fi

# Root phase (supports both sudo re-exec and direct `sudo ./scripts/install.sh`)
trap '' HUP PIPE
TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
    TARGET_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
fi
[[ -n "$TARGET_USER" && "$TARGET_USER" != "root" && "$TARGET_USER" != "loginwindow" ]] || {
    echo "Error: cannot resolve active non-root console user." >&2
    exit 1
}
TARGET_UID="$(id -u "$TARGET_USER" 2>/dev/null || true)"
[[ "$TARGET_UID" =~ ^[0-9]+$ && "$TARGET_UID" -ge 500 ]] || {
    echo "Error: target user '$TARGET_USER' must have uid >= 500 (got '$TARGET_UID')." >&2
    exit 1
}
TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2; exit}')"
[[ -n "$TARGET_HOME" && -d "$TARGET_HOME" && ! -L "$TARGET_HOME" && "$TARGET_HOME" == /Users/* ]] || {
    echo "Error: unsafe or missing home directory for '$TARGET_USER': '$TARGET_HOME'" >&2
    exit 1
}

if ! resolve_artifact_root; then
    if [[ -f "$ROOT_DIR/Package.swift" ]]; then
        sudo -u "$TARGET_USER" "$ROOT_DIR/scripts/build.sh"
        resolve_artifact_root || { echo "Error: build succeeded but artifacts are missing." >&2; exit 1; }
    else
        echo "Error: release artifacts not found in $ROOT_DIR." >&2
        exit 1
    fi
fi

# Verify candidate binaries before touching system state
codesign --verify --deep --strict "$ARTIFACT_APP" >/dev/null
codesign --verify --strict "$ARTIFACT_CLI" "$ARTIFACT_DAEMON" >/dev/null

check_root_dir /usr 0
check_root_dir /usr/local 0
check_root_dir /usr/local/libexec 1
check_root_dir /Library 0
check_root_dir "/Library/Application Support" 0
check_root_dir "$SUPPORT_DIR" 1
check_root_dir /Library/LaunchDaemons 1

mkdir -p /usr/local/libexec "$SUPPORT_DIR"
chown root:wheel /usr/local/libexec "$SUPPORT_DIR"
chmod 0755 /usr/local/libexec "$SUPPORT_DIR"

# Remove any legacy dev auto-updater artifacts if present
launchctl bootout system/com.macdischarge.daemon-updater 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.macdischarge.daemon-updater.plist \
      "$SUPPORT_DIR/auto_upgrade.json" \
      /usr/local/libexec/mac-discharge-ops \
      /usr/local/libexec/mac-discharge-admin
launchctl bootout "gui/$TARGET_UID/com.macdischarge.updater" 2>/dev/null || true
rm -f "$TARGET_HOME/Library/LaunchAgents/com.macdischarge.updater.plist" \
      "$TARGET_HOME/.local/state/mac-discharge/local-source.json" \
      "$TARGET_HOME/.local/libexec/mac-discharge-ops"

# Stop running Menu Bar app cleanly before swapping bundle
MENUBAR_LABEL="com.macdischarge.menubar"
MENUBAR_PLIST="$TARGET_HOME/Library/LaunchAgents/${MENUBAR_LABEL}.plist"
if [[ -f "$MENUBAR_PLIST" && ! -L "$MENUBAR_PLIST" ]]; then
    launchctl bootout "gui/$TARGET_UID/$MENUBAR_LABEL" 2>/dev/null || true
    for _ in $(seq 1 20); do
        if ! launchctl print "gui/$TARGET_UID/$MENUBAR_LABEL" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
fi
pkill -u "$TARGET_UID" -x MacDischarge 2>/dev/null || true
sleep 0.2

# Install user-space Menu Bar app and CLI
USER_APP_DIR="$TARGET_HOME/Applications"
USER_BIN_DIR="$TARGET_HOME/.local/bin"
APP_DST="$USER_APP_DIR/MacDischarge.app"
CLI_DST="$USER_BIN_DIR/mac-discharge"

mkdir -p "$USER_APP_DIR" "$USER_BIN_DIR"
chown "$TARGET_UID:staff" "$USER_APP_DIR" "$USER_BIN_DIR"

APP_STAGE="$USER_APP_DIR/.MacDischarge.app.staging.$$"
APP_OLD="$USER_APP_DIR/.MacDischarge.app.old.$$"
rm -rf "$APP_STAGE" "$APP_OLD"
cp -R "$ARTIFACT_APP" "$APP_STAGE"
chown -R "$TARGET_UID:staff" "$APP_STAGE"
[[ -d "$APP_DST" ]] && mv "$APP_DST" "$APP_OLD"
if ! mv "$APP_STAGE" "$APP_DST"; then
    [[ -d "$APP_OLD" && ! -e "$APP_DST" ]] && mv "$APP_OLD" "$APP_DST" || true
    echo "Error: failed to install $APP_DST" >&2
    exit 1
fi
rm -rf "$APP_OLD"

CLI_STAGE="$(mktemp "$USER_BIN_DIR/.mac-discharge.staging.XXXXXX")"
cp -p "$ARTIFACT_CLI" "$CLI_STAGE"
chown "$TARGET_UID:staff" "$CLI_STAGE"
chmod 0755 "$CLI_STAGE"
mv -f "$CLI_STAGE" "$CLI_DST"

# Update legacy LaunchAgent plist path safely if it exists (no sed interpolation)
if [[ -f "$MENUBAR_PLIST" && ! -L "$MENUBAR_PLIST" ]]; then
    CUR_ARG0="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$MENUBAR_PLIST" 2>/dev/null || true)"
    if [[ "$CUR_ARG0" == "/Applications/MacDischarge.app/Contents/MacOS/MacDischarge" ]]; then
        /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $APP_DST/Contents/MacOS/MacDischarge" "$MENUBAR_PLIST"
        plutil -convert xml1 "$MENUBAR_PLIST"
        plutil -lint "$MENUBAR_PLIST" >/dev/null
        chown "$TARGET_UID:staff" "$MENUBAR_PLIST"
    fi
fi

# Extract lowercase 40-hex SHA-256 CDHashes of installed clients for PeerAuthorizer
extract_cdhash() {
    local bin="$1"
    local h
    h="$(codesign -dvvv "$bin" 2>&1 | awk -F= '/^CDHash=/{print tolower($2); exit}')"
    [[ "$h" =~ ^[0-9a-f]{40}$ ]] || {
        echo "Error: failed to extract SHA-256 CDHash for $bin" >&2
        exit 1
    }
    printf '%s\n' "$h"
}

APP_CDHASH="$(extract_cdhash "$APP_DST/Contents/MacOS/MacDischarge")"
CLI_CDHASH="$(extract_cdhash "$CLI_DST")"

ALLOWLIST_TMP="$(mktemp "$SUPPORT_DIR/.allowed_clients.json.XXXXXX")"
printf '{"cdhashes":["%s","%s"]}\n' "$APP_CDHASH" "$CLI_CDHASH" > "$ALLOWLIST_TMP"
chown root:wheel "$ALLOWLIST_TMP"
chmod 0644 "$ALLOWLIST_TMP"
mv -f "$ALLOWLIST_TMP" "$ALLOWLIST_PATH"

# Prepare live daemon handoff if upgrading in-place
if [[ -S "$SOCKET_PATH" ]] && command -v nc >/dev/null 2>&1; then
    printf '{"command":"prepare_upgrade","handoffTTLSeconds":30}\n' | nc -U -w 3 "$SOCKET_PATH" >/dev/null 2>&1 || true
fi

# Atomically install root daemon
DAEMON_STAGE="$(mktemp "/usr/local/libexec/.mac-discharge-daemon.staging.XXXXXX")"
cp -p "$ARTIFACT_DAEMON" "$DAEMON_STAGE"
chown root:wheel "$DAEMON_STAGE"
chmod 0755 "$DAEMON_STAGE"
codesign --verify --strict "$DAEMON_STAGE" >/dev/null
mv -f "$DAEMON_STAGE" "$DAEMON_DST"

# Write static LaunchDaemon plist safely
PLIST_TMP="$(mktemp "/Library/LaunchDaemons/.${DAEMON_LABEL}.plist.XXXXXX")"
cat > "$PLIST_TMP" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.macdischarge.daemon</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/local/libexec/mac-discharge-daemon</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/var/log/mac-discharge.log</string>
    <key>StandardErrorPath</key>
    <string>/var/log/mac-discharge.log</string>
</dict>
</plist>
PLIST
plutil -convert xml1 "$PLIST_TMP"
plutil -lint "$PLIST_TMP" >/dev/null
chown root:wheel "$PLIST_TMP"
chmod 0644 "$PLIST_TMP"
mv -f "$PLIST_TMP" "$DAEMON_PLIST"

# Reload LaunchDaemon
launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true
for _ in $(seq 1 40); do
    if ! launchctl print "system/$DAEMON_LABEL" >/dev/null 2>&1; then
        break
    fi
    sleep 0.1
done

BOOT_OK=0
for _ in 1 2 3 4; do
    if launchctl bootstrap system "$DAEMON_PLIST" 2>/dev/null; then
        BOOT_OK=1
        break
    fi
    sleep 0.4
done
[[ "$BOOT_OK" -eq 1 ]] || {
    echo "Error: failed to bootstrap $DAEMON_PLIST" >&2
    exit 1
}

# Wait briefly for root daemon socket readiness
for _ in $(seq 1 30); do
    if [[ -S "$SOCKET_PATH" ]]; then
        break
    fi
    sleep 0.1
done

if [[ "$NO_LAUNCH" -eq 0 ]]; then
    if [[ -f "$MENUBAR_PLIST" && ! -L "$MENUBAR_PLIST" ]]; then
        launchctl bootstrap "gui/$TARGET_UID" "$MENUBAR_PLIST" >/dev/null 2>&1 \
            || launchctl asuser "$TARGET_UID" open "$APP_DST" >/dev/null 2>&1 \
            || true
    else
        launchctl asuser "$TARGET_UID" open "$APP_DST" >/dev/null 2>&1 || true
    fi
fi

echo "Installed MacDischarge:"
echo "  Daemon:    $DAEMON_DST ($DAEMON_LABEL)"
echo "  Allowlist: $ALLOWLIST_PATH"
echo "  App:       $APP_DST"
echo "  CLI:       $CLI_DST"
if [[ ":$PATH:" != *":$USER_BIN_DIR:"* ]]; then
    echo "Note: add $USER_BIN_DIR to your PATH (e.g. export PATH=\"\$HOME/.local/bin:\$PATH\")."
fi
