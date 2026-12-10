#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CORE_SCRIPT="${SCRIPT_DIR}/iiitm-autologin.sh"
BIN_DIR="${HOME}/.local/bin"
INSTALLED_BIN="${BIN_DIR}/iiitm-autologin"
SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"
NM_POPUP_CONF="/etc/NetworkManager/conf.d/99-iiitm-no-captive-popup.conf"
NM_DISPATCHER="/etc/NetworkManager/dispatcher.d/90-iiitm-autologin"

if ! command -v curl >/dev/null 2>&1; then
    printf '[ERROR] curl is required but not installed. Please install curl and re-run.\n' >&2
    exit 1
fi

# Source helper functions without running main
# shellcheck disable=SC1090
source "$CORE_SCRIPT"

printf '\n============================================================\n'
printf '   ABV-IIITM Gwalior Campus Auto-Login Installer (Linux)\n'
printf '============================================================\n\n'

UNINSTALL_SCRIPT="${SCRIPT_DIR}/uninstall.sh"
SHARE_DIR="${HOME}/.local/share/iiitm-autologin"
mkdir -p "$BIN_DIR" "$SHARE_DIR"
install -m 755 "$CORE_SCRIPT" "$INSTALLED_BIN"
if [[ -f "$UNINSTALL_SCRIPT" ]]; then
    install -m 755 "$UNINSTALL_SCRIPT" "${SHARE_DIR}/uninstall.sh"
fi
printf '[OK] Installed CLI to %s\n' "$INSTALLED_BIN"

case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *)
        printf '[WARN] %s is not in your PATH. Add this to ~/.bashrc or ~/.zshrc:\n' "$BIN_DIR"
        printf '       export PATH="%s:$PATH"\n' "$BIN_DIR"
        ;;
esac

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
if [[ "${CRED_BACKEND:-file}" == "keyring" ]]; then
    printf '[OK] Credentials saved securely in your system keyring (secret-tool).\n'
else
    printf '[OK] Credentials saved to %s/credentials (chmod 600).\n' "$(get_config_dir)"
    printf '     (Install libsecret-tools / secret-tool if you prefer keyring storage.)\n'
fi

if command -v systemctl >/dev/null 2>&1; then
    mkdir -p "$SYSTEMD_USER_DIR"
    cat > "${SYSTEMD_USER_DIR}/iiitm-autologin.service" <<EOF
[Unit]
Description=ABV-IIITM Gwalior Campus Auto-Login
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${INSTALLED_BIN} login --quiet
EOF

    cat > "${SYSTEMD_USER_DIR}/iiitm-autologin.timer" <<'EOF'
[Unit]
Description=Periodic check for ABV-IIITM Gwalior Campus Auto-Login

[Timer]
OnBootSec=10s
OnUnitActiveSec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF

    if systemctl --user daemon-reload >/dev/null 2>&1; then
        systemctl --user enable --now iiitm-autologin.timer >/dev/null 2>&1 || true
        printf '[OK] Enabled systemd user service and 15-minute timer.\n'
    else
        printf '[WARN] systemctl --user is unavailable in this session; service files were written to %s.\n' "$SYSTEMD_USER_DIR"
    fi
fi

if command -v nmcli >/dev/null 2>&1; then
    printf '\n------------------------------------------------------------\n'
    printf '  NetworkManager Integration & Browser Popup Suppression\n'
    printf '------------------------------------------------------------\n'
    printf '1) Instant Login Hook on Ethernet/Wi-Fi Connect (Default: [Y]):\n'
    printf '   Adds a tiny NetworkManager dispatcher script so login triggers\n'
    printf '   immediately when you plug in Ethernet or wake from sleep.\n'
    read -r -p "Install NetworkManager instant-connect hook? (requires sudo) [Y/n] " hook_ans
    if [[ ! "$hook_ans" =~ ^[Nn] ]]; then
        current_user="$(id -un)"
        sudo tee "$NM_DISPATCHER" >/dev/null <<EOF
#!/usr/bin/env bash
ACTION="\$2"
if [[ "\$ACTION" == "up" || "\$ACTION" == "connectivity-change" ]]; then
    systemctl --machine="${current_user}@.host" --user start --no-block iiitm-autologin.service >/dev/null 2>&1 || true
fi
EOF
        sudo chmod 755 "$NM_DISPATCHER"
        printf '[OK] Installed %s\n' "$NM_DISPATCHER"
    fi

    printf '\n2) Captive-Portal Browser Auto-Popup Suppression (Default: [Y]):\n'
    printf '   [Y] Default - Disable NetworkManager connectivity captive-portal popup:\n'
    printf '       * Stops your desktop from auto-opening a browser before auto-login\n'
    printf '         completes (prevents restored tabs from getting hijacked).\n'
    printf '       * Side effect: On public Wi-Fi (hotels/airports), open a browser\n'
    printf '         manually to sign in.\n'
    printf '       * Reversible anytime via "iiitm-autologin toggle-popup" or uninstall.sh.\n'
    printf '   [N] Skip - Keep NetworkManager default behavior:\n'
    printf '       * No sudo config change; public Wi-Fi still auto-pops a login prompt.\n'
    printf '       * Trade-off: Desktop may occasionally open a browser tab on boot.\n'
    read -r -p "Suppress NetworkManager captive-portal popup? (requires sudo) [Y/n] " pop_ans
    if [[ ! "$pop_ans" =~ ^[Nn] ]]; then
        printf '[connectivity]\nenabled=false\n' | sudo tee "$NM_POPUP_CONF" >/dev/null
        sudo systemctl reload NetworkManager 2>/dev/null || sudo nmcli general reload 2>/dev/null || true
        load_state
        NM_POPUP_MODIFIED=1
        save_state
        printf '[OK] Created %s and reloaded NetworkManager.\n' "$NM_POPUP_CONF"
    fi
fi

printf '\n============================================================\n'
printf '   Setup Complete!\n'
printf '============================================================\n'
printf 'Try: iiitm-autologin status\n\n'
