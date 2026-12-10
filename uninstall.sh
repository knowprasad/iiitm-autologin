#!/usr/bin/env bash
# Universal Unix uninstaller for macOS (Darwin) and Linux
set -euo pipefail

LOCAL_UNINSTALL="${HOME}/.local/share/iiitm-autologin/uninstall.sh"
if [[ -x "$LOCAL_UNINSTALL" ]]; then
    if [[ -r /dev/tty ]]; then
        exec bash "$LOCAL_UNINSTALL" </dev/tty
    else
        exec bash "$LOCAL_UNINSTALL"
    fi
fi

OS_NAME="$(uname -s 2>/dev/null || printf 'Unknown')"
case "$OS_NAME" in
    Darwin) PLATFORM_DIR="macos" ;;
    Linux)  PLATFORM_DIR="linux" ;;
    *)
        printf '[ERROR] Unsupported OS "%s" for uninstall.sh.\n' "$OS_NAME" >&2
        printf 'On Windows PowerShell, run:\n' >&2
        printf '  irm https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/uninstall.ps1 | iex\n' >&2
        exit 1
        ;;
esac

TMP_SCRIPT="$(mktemp)"
trap 'rm -f "$TMP_SCRIPT"' EXIT

curl -fsSL "https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/${PLATFORM_DIR}/uninstall.sh" -o "$TMP_SCRIPT"
chmod +x "$TMP_SCRIPT"

if [[ -r /dev/tty ]]; then
    bash "$TMP_SCRIPT" </dev/tty
else
    bash "$TMP_SCRIPT"
fi
