#!/usr/bin/env bash
# Bash 3.2 + BSD userland compatible installer for macOS
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CORE_SCRIPT="${SCRIPT_DIR}/iiitm-autologin.sh"
UNINSTALL_SCRIPT="${SCRIPT_DIR}/uninstall.sh"
BIN_DIR="${HOME}/.local/bin"
SHARE_DIR="${HOME}/.local/share/iiitm-autologin"
INSTALLED_BIN="${BIN_DIR}/iiitm-autologin"

if ! command -v curl >/dev/null 2>&1; then
    printf '[ERROR] curl is required but not found.\n' >&2
    exit 1
fi

# shellcheck disable=SC1090
source "$CORE_SCRIPT"

printf '\n============================================================\n'
printf '   ABV-IIITM Gwalior Campus Auto-Login Installer (macOS)\n'
printf '============================================================\n\n'

mkdir -p "$BIN_DIR" "$SHARE_DIR"
install -m 755 "$CORE_SCRIPT" "$INSTALLED_BIN"
if [[ -f "$UNINSTALL_SCRIPT" ]]; then
    install -m 755 "$UNINSTALL_SCRIPT" "${SHARE_DIR}/uninstall.sh"
fi
printf '[OK] Installed CLI to %s\n' "$INSTALLED_BIN"

ensure_local_bin_in_profile() {
    local profile_file
    case "${SHELL:-/bin/zsh}" in
        *zsh*) profile_file="${HOME}/.zprofile" ;;
        *)     profile_file="${HOME}/.bash_profile" ;;
    esac

    case ":${PATH}:" in
        *":${BIN_DIR}:"*) return 0 ;;
    esac

    if [[ -f "$profile_file" ]] && grep -q '\.local/bin' "$profile_file" 2>/dev/null; then
        return 0
    fi

    {
        printf '\n# Added by iiitm-autologin\n'
        printf 'export PATH="$HOME/.local/bin:$PATH"\n'
    } >> "$profile_file"
    printf '[OK] Added ~/.local/bin to PATH in %s (active in new Terminal tabs).\n' "$profile_file"
}

ensure_local_bin_in_profile

# Ensure interactive prompts work even when invoked via `curl ... | bash`
if [[ ! -t 0 ]] && [[ -r /dev/tty ]]; then
    exec </dev/tty
fi

on_campus=0
if is_portal_reachable; then
    on_campus=1
    printf '[OK] Campus portal (gateway.iiitm.ac.in:8090) is reachable.\n\n'
else
    printf '[INFO] Campus portal is currently unreachable (you appear off-campus).\n'
    printf '       Credentials will be saved now and verified next time you connect.\n\n'
fi

while true; do
    read -r -p "Institute Username (e.g. imt_2022001): " username
    if [[ -z "${username// /}" ]]; then
        printf 'Username cannot be empty.\n'
        continue
    fi
    read -r -s -p "Institute Password (input hidden): " password
    printf '\n'
    if [[ -z "$password" ]]; then
        printf 'Password cannot be empty.\n'
        continue
    fi

    if [[ "$on_campus" -eq 1 ]]; then
        printf 'Verifying credentials with campus firewall...\n'
        sophos_login_request "$username" "$password"
        if [[ "$PARSED_STATUS" == "LIVE" ]]; then
            printf '[OK] Verified! %s\n' "${PARSED_MESSAGE:-Signed in}"
            record_auth_success "${PARSED_MESSAGE:-Signed in}"
            break
        elif [[ "$PARSED_STATUS" == "LOGIN" ]]; then
            printf '[ERROR] Portal rejected login: %s\n' "$PARSED_MESSAGE"
            read -r -p "Re-enter credentials? [Y/n] " retry
            if [[ "$retry" =~ ^[Nn] ]]; then
                break
            fi
            continue
        else
            printf '[WARN] Could not verify (%s): %s\n' "$PARSED_STATUS" "$PARSED_MESSAGE"
            read -r -p "Save these credentials anyway? [Y/n] " save_anyway
            if [[ ! "$save_anyway" =~ ^[Nn] ]]; then
                break
            fi
        fi
    else
        break
    fi
done

save_credentials "$username" "$password" "auto"
clear_auth_pause
if [[ "${CRED_BACKEND:-file}" == "keychain" ]]; then
    printf '[OK] Password saved encrypted in your macOS Login Keychain.\n'
else
    printf '[OK] Credentials saved to %s/credentials (chmod 600).\n' "$(get_config_dir)"
fi

PLIST_PATH="$(get_launch_agent_plist)"
mkdir -p "$(dirname "$PLIST_PATH")"
render_launch_agent_plist "$INSTALLED_BIN" > "$PLIST_PATH"
chmod 644 "$PLIST_PATH"

printf '\n[INFO] Registering macOS LaunchAgent (%s)...\n' "$LAUNCH_AGENT_LABEL"
printf '       (Note: macOS shows a standard one-time "Background Items Added" banner — that is expected.)\n'
if command -v launchctl >/dev/null 2>&1; then
    uid="$(id -u)"
    launchctl bootout "gui/${uid}" "$PLIST_PATH" >/dev/null 2>&1 || launchctl unload "$PLIST_PATH" >/dev/null 2>&1 || true
    if launchctl bootstrap "gui/${uid}" "$PLIST_PATH" >/dev/null 2>&1 || launchctl load -w "$PLIST_PATH" >/dev/null 2>&1; then
        printf '[OK] LaunchAgent active (runs on login, Wi-Fi/Ethernet changes, and every 15m).\n'
    else
        printf '[WARN] Could not bootstrap LaunchAgent automatically; it will load on next login.\n'
    fi
fi

if command -v defaults >/dev/null 2>&1; then
    printf '\n------------------------------------------------------------\n'
    printf '  Captive-Portal Popup Suppression (Recommended: Default [Y])\n'
    printf '------------------------------------------------------------\n'
    printf '  [Y] Default - Disable macOS Captive Network Assistant popup:\n'
    printf '      * Stops macOS from auto-opening its captive login window or\n'
    printf '        hijacking restored browser tabs before background sign-in finishes.\n'
    printf '      * Side effect: On public Wi-Fi (hotels/airports), open Safari/Chrome\n'
    printf '        manually (e.g. http://neverssl.com) to sign in.\n'
    printf '      * Reversible anytime via "iiitm-autologin toggle-popup" or uninstall.\n'
    printf '  [N] Skip - Keep macOS default behavior:\n'
    printf '      * No sudo prompt needed; hotel/airport Wi-Fi auto-pops normally.\n'
    printf '      * Trade-off: macOS may occasionally pop open the login window at boot.\n\n'

    read -r -p "Suppress macOS Captive Network Assistant popup? (requires sudo) [Y/n] " pop_ans
    if [[ ! "$pop_ans" =~ ^[Nn] ]]; then
        if sudo defaults write "$CAPTIVE_CONTROL_PLIST" Active -bool false; then
            load_state
            MAC_POPUP_MODIFIED=1
            save_state
            printf '[OK] Suppressed macOS Captive Network Assistant popup.\n'
        else
            printf '[WARN] Could not update preference; keeping macOS default.\n'
        fi
    fi
fi

printf '\n============================================================\n'
printf '   Setup Complete!\n'
printf '============================================================\n'
printf 'Open a new Terminal tab (or run ~/.local/bin/iiitm-autologin) and use:\n'
printf '  iiitm-autologin status\n'
printf '  iiitm-autologin uninstall\n\n'
