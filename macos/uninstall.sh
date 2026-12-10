#!/usr/bin/env bash
# Bash 3.2 + BSD userland compatible uninstaller for macOS
set -euo pipefail

BIN_PATH="${HOME}/.local/bin/iiitm-autologin"
SHARE_DIR="${HOME}/.local/share/iiitm-autologin"
PLIST_PATH="${HOME}/Library/LaunchAgents/in.ac.iiitm.autologin.plist"
CONFIG_DIR="${IIITM_AUTOLOGIN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/iiitm-autologin}"
STATE_DIR="${IIITM_AUTOLOGIN_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/iiitm-autologin}"
CAPTIVE_CONTROL_PLIST="/Library/Preferences/SystemConfiguration/com.apple.captive.control"

printf '\n=== Uninstalling IIITM-AutoLogin (macOS) ===\n\n'

# Ensure interactive prompts work even when invoked via `curl ... | bash`
if [[ ! -t 0 ]] && [[ -r /dev/tty ]]; then
    exec </dev/tty
fi

if command -v launchctl >/dev/null 2>&1 && [[ -f "$PLIST_PATH" ]]; then
    uid="$(id -u)"
    launchctl bootout "gui/${uid}" "$PLIST_PATH" >/dev/null 2>&1 || launchctl unload "$PLIST_PATH" >/dev/null 2>&1 || true
fi
rm -f "$PLIST_PATH"
printf '[OK] Removed LaunchAgent (%s).\n' "$PLIST_PATH"

if command -v defaults >/dev/null 2>&1; then
    val="$(defaults read "$CAPTIVE_CONTROL_PLIST" Active 2>/dev/null || true)"
    if [[ "$val" == "0" || "$val" == "false" || "$val" == "FALSE" ]]; then
        read -r -p "Restore macOS default Captive Network Assistant popup? (requires sudo) [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            sudo defaults delete "$CAPTIVE_CONTROL_PLIST" Active 2>/dev/null || sudo defaults write "$CAPTIVE_CONTROL_PLIST" Active -bool true || true
            printf '[OK] Restored macOS default Captive Network Assistant setting.\n'
        fi
    fi
fi

if [[ -f "${CONFIG_DIR}/config" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_DIR}/config" 2>/dev/null || true
    if [[ "${CRED_BACKEND:-}" == "keychain" ]] && [[ -n "${USERNAME:-}" ]] && command -v security >/dev/null 2>&1; then
        security delete-generic-password -a "$USERNAME" -s "iiitm-autologin" >/dev/null 2>&1 || true
        printf '[OK] Removed saved password from macOS Keychain.\n'
    fi
fi

rm -f "$BIN_PATH"
rm -rf "$SHARE_DIR" "$CONFIG_DIR" "$STATE_DIR"
printf '[OK] Removed CLI, configuration, and logs.\n'
printf '\nUninstall complete.\n'
