#!/usr/bin/env bash
set -euo pipefail

for tool in curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf '[ERROR] Required tool "%s" is missing. Please install %s and re-run.\n' "$tool" "$tool" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TAR_PATH="${TMP_DIR}/package.tar.gz"

if [[ -n "${IIITM_AUTOLOGIN_REF:-}" ]]; then
    REF="$IIITM_AUTOLOGIN_REF"
    TAR_URL="https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/${REF}.tar.gz"
    printf 'Downloading iiitm-autologin (%s)...\n' "$REF"
    curl -fsSL "$TAR_URL" -o "$TAR_PATH"
else
    RELEASE_URL="https://github.com/knowprasad/iiitm-autologin/releases/latest/download/iiitm-autologin-linux.tar.gz"
    FALLBACK_URL="https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/main.tar.gz"
    printf 'Downloading iiitm-autologin (latest release)...\n'
    if ! curl -fsSL "$RELEASE_URL" -o "$TAR_PATH" 2>/dev/null; then
        printf 'Release asset unavailable; falling back to main branch...\n'
        curl -fsSL "$FALLBACK_URL" -o "$TAR_PATH"
    fi
fi

tar -xzf "$TAR_PATH" -C "$TMP_DIR"

installer="$(find "$TMP_DIR" -type f -path '*/linux/install.sh' | head -n 1)"
if [[ -z "$installer" ]]; then
    printf '[ERROR] Could not locate linux/install.sh inside downloaded archive.\n' >&2
    exit 1
fi

linux_dir="$(dirname "$installer")"
chmod +x "${linux_dir}/"*.sh

if [[ -r /dev/tty ]]; then
    bash "$installer" </dev/tty
else
    bash "$installer"
fi
