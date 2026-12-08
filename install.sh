#!/usr/bin/env bash
set -euo pipefail

for tool in curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf '[ERROR] Required tool "%s" is missing. Please install %s and re-run.\n' "$tool" "$tool" >&2
        exit 1
    fi
done

REF="${IIITM_AUTOLOGIN_REF:-main}"
TAR_URL="https://github.com/knowprasad/iiitm-autologin/archive/refs/heads/${REF}.tar.gz"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

printf 'Downloading iiitm-autologin (%s)...\n' "$REF"
curl -fsSL "$TAR_URL" -o "${TMP_DIR}/repo.tar.gz"
tar -xzf "${TMP_DIR}/repo.tar.gz" -C "$TMP_DIR"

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
