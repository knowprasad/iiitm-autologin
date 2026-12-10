#!/usr/bin/env bash
# Universal Unix bootstrapper for macOS (Darwin) and Linux
set -euo pipefail

for tool in curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf '[ERROR] Required tool "%s" is missing. Please install %s and re-run.\n' "$tool" "$tool" >&2
        exit 1
    fi
done

OS_NAME="$(uname -s 2>/dev/null || printf 'Unknown')"
case "$OS_NAME" in
    Darwin)
        PLATFORM_DIR="macos"
        ASSET_NAME="iiitm-autologin-macos.tar.gz"
        ;;
    Linux)
        PLATFORM_DIR="linux"
        ASSET_NAME="iiitm-autologin-linux.tar.gz"
        ;;
    *)
        printf '[ERROR] Unsupported OS "%s" for install.sh.\n' "$OS_NAME" >&2
        printf 'On Windows PowerShell, run:\n' >&2
        printf '  irm https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/install.ps1 | iex\n' >&2
        exit 1
        ;;
esac

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TAR_PATH="${TMP_DIR}/package.tar.gz"

if [[ -n "${IIITM_AUTOLOGIN_REF:-}" ]]; then
    REF="$IIITM_AUTOLOGIN_REF"
    TAR_URL="https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/${REF}.tar.gz"
    printf 'Downloading iiitm-autologin (%s) for %s...\n' "$REF" "$OS_NAME"
    curl -fsSL "$TAR_URL" -o "$TAR_PATH"
else
    RELEASE_URL="https://github.com/knowprasad/iiitm-autologin/releases/latest/download/${ASSET_NAME}"
    FALLBACK_URL="https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/main.tar.gz"
    printf 'Downloading iiitm-autologin (latest release for %s)...\n' "$OS_NAME"
    if ! curl -fsSL "$RELEASE_URL" -o "$TAR_PATH" 2>/dev/null; then
        printf 'Release asset unavailable; falling back to main branch...\n'
        curl -fsSL "$FALLBACK_URL" -o "$TAR_PATH"
    fi
fi

tar -xzf "$TAR_PATH" -C "$TMP_DIR"

installer="$(find "$TMP_DIR" -type f -path "*/${PLATFORM_DIR}/install.sh" | head -n 1)"
if [[ -z "$installer" ]]; then
    printf '[ERROR] Could not locate %s/install.sh inside downloaded archive.\n' "$PLATFORM_DIR" >&2
    exit 1
fi

plat_dir="$(dirname "$installer")"
chmod +x "${plat_dir}/"*.sh

if [[ -r /dev/tty ]]; then
    bash "$installer" </dev/tty
else
    bash "$installer"
fi
