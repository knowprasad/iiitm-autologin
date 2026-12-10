#!/usr/bin/env bash
set -euo pipefail

BIN_PATH="${HOME}/.local/bin/iiitm-autologin"
SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"
CONFIG_DIR="${IIITM_AUTOLOGIN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/iiitm-autologin}"
STATE_DIR="${IIITM_AUTOLOGIN_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/iiitm-autologin}"
NM_POPUP_CONF="/etc/NetworkManager/conf.d/99-iiitm-no-captive-popup.conf"
NM_DISPATCHER="/etc/NetworkManager/dispatcher.d/90-iiitm-autologin"

printf '\n=== Uninstalling IIITM-AutoLogin (Linux) ===\n\n'

# Ensure interactive prompts work even when invoked via `curl ... | bash`
if [[ ! -t 0 ]] && [[ -r /dev/tty ]]; then
    exec </dev/tty
fi

if command -v systemctl >/dev/null 2>&1; then
    systemctl --user disable --now iiitm-autologin.timer >/dev/null 2>&1 || true
    systemctl --user disable --now iiitm-autologin.service >/dev/null 2>&1 || true
fi

rm -f "${SYSTEMD_USER_DIR}/iiitm-autologin.timer" "${SYSTEMD_USER_DIR}/iiitm-autologin.service"
if command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
fi
printf '[OK] Removed systemd user service and timer.\n'

need_nm_reload=0
if [[ -f "$NM_DISPATCHER" ]]; then
    sudo rm -f "$NM_DISPATCHER"
    printf '[OK] Removed %s\n' "$NM_DISPATCHER"
fi

if [[ -f "$NM_POPUP_CONF" ]]; then
    read -r -p "Restore NetworkManager default captive-portal checking (remove ${NM_POPUP_CONF})? [Y/n] " ans
    if [[ ! "$ans" =~ ^[Nn] ]]; then
        sudo rm -f "$NM_POPUP_CONF"
        need_nm_reload=1
        printf '[OK] Removed %s\n' "$NM_POPUP_CONF"
    fi
fi

if [[ "$need_nm_reload" -eq 1 ]] && command -v nmcli >/dev/null 2>&1; then
    sudo systemctl reload NetworkManager 2>/dev/null || sudo nmcli general reload 2>/dev/null || true
fi

if [[ -f "${CONFIG_DIR}/config" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_DIR}/config" 2>/dev/null || true
    if [[ "${CRED_BACKEND:-}" == "keyring" ]] && [[ -n "${USERNAME:-}" ]] && command -v secret-tool >/dev/null 2>&1; then
        secret-tool clear service "iiitm-autologin" username "$USERNAME" 2>/dev/null || true
    fi
fi

rm -f "$BIN_PATH"
rm -rf "${HOME}/.local/share/iiitm-autologin" "$CONFIG_DIR" "$STATE_DIR"
printf '[OK] Removed binary, configuration, credentials, and logs.\n'
printf '\nUninstall complete.\n'
