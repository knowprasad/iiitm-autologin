#!/usr/bin/env bash
set -euo pipefail

PORTAL_HOST="gateway.iiitm.ac.in"
PORTAL_PORT="8090"
PORTAL_BASE_URL="https://${PORTAL_HOST}:${PORTAL_PORT}"
CONNECT_TEST_URL="http://www.msftconnecttest.com/connecttest.txt"
CONNECT_TEST_EXPECTED="Microsoft Connect Test"
NM_POPUP_CONF="/etc/NetworkManager/conf.d/99-iiitm-no-captive-popup.conf"
NM_DISPATCHER="/etc/NetworkManager/dispatcher.d/90-iiitm-autologin"
KEYRING_SERVICE="iiitm-autologin"

get_config_dir() {
    printf '%s\n' "${IIITM_AUTOLOGIN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/iiitm-autologin}"
}

get_state_dir() {
    printf '%s\n' "${IIITM_AUTOLOGIN_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/iiitm-autologin}"
}

ensure_dirs() {
    local cfg state
    cfg="$(get_config_dir)"
    state="$(get_state_dir)"
    mkdir -p "$cfg" "$state"
    chmod 700 "$cfg" 2>/dev/null || true
}

log_msg() {
    local level="${1:-INFO}"
    local msg="${2:-}"
    local state_dir log_file ts
    state_dir="$(get_state_dir)"
    mkdir -p "$state_dir" 2>/dev/null || return 0
    log_file="${state_dir}/autologin.log"

    if [[ -f "$log_file" ]]; then
        local size=0
        size="$(wc -c < "$log_file" 2>/dev/null || printf '0')"
        if [[ "$size" -gt 102400 ]]; then
            mv -f "$log_file" "${log_file}.old" 2>/dev/null || true
        fi
    fi

    ts="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf 'unknown-time')"
    printf '[%s] [%s] %s\n' "$ts" "$level" "$msg" >> "$log_file" 2>/dev/null || true
}

format_sophos_username() {
    local username="${1:-}"
    printf '%s' "${username//\'/\'\'}"
}

url_encode() {
    local LC_ALL=C
    local str="${1:-}"
    local length="${#str}"
    local i ch hex out=""
    for (( i = 0; i < length; i++ )); do
        ch="${str:i:1}"
        case "$ch" in
            [a-zA-Z0-9._~-])
                out+="$ch"
                ;;
            *)
                printf -v hex '%%%02X' "'$ch"
                out+="$hex"
                ;;
        esac
    done
    printf '%s' "$out"
}

current_epoch_ms() {
    local ms
    ms="$(date +%s%3N 2>/dev/null || true)"
    if [[ "$ms" =~ ^[0-9]{13,}$ ]]; then
        printf '%s' "$ms"
    else
        printf '%s000' "$(date +%s)"
    fi
}

build_sophos_form_body() {
    local mode="$1"
    local username="$2"
    local password="${3:-}"
    local epoch_ms="${4:-}"
    if [[ -z "$epoch_ms" ]]; then
        epoch_ms="$(current_epoch_ms)"
    fi

    local formatted_user encoded_user encoded_pass
    formatted_user="$(format_sophos_username "$username")"
    encoded_user="$(url_encode "$formatted_user")"

    if [[ "$mode" == "193" ]]; then
        printf 'mode=%s&username=%s&a=%s&producttype=0' "$mode" "$encoded_user" "$epoch_ms"
    else
        encoded_pass="$(url_encode "$password")"
        printf 'mode=%s&username=%s&password=%s&a=%s&producttype=0' "$mode" "$encoded_user" "$encoded_pass" "$epoch_ms"
    fi
}

# Sets global PARSED_STATUS and PARSED_MESSAGE
parse_sophos_xml() {
    local xml="${1:-}"
    PARSED_STATUS=""
    PARSED_MESSAGE=""

    if [[ -z "$xml" ]]; then
        PARSED_STATUS="PARSE_ERROR"
        PARSED_MESSAGE="Empty response from firewall"
        return 1
    fi

    local flat
    flat="$(printf '%s' "$xml" | tr '\r\n' '  ')"

    if [[ "$flat" =~ \<status\>[[:space:]]*([^<]*[^[:space:]<])[[:space:]]*\</status\> ]]; then
        PARSED_STATUS="${BASH_REMATCH[1]}"
    else
        PARSED_STATUS="PARSE_ERROR"
        PARSED_MESSAGE="Missing <status> tag in firewall response"
        return 1
    fi

    if [[ "$flat" =~ \<message\>[[:space:]]*([^<]*)[[:space:]]*\</message\> ]]; then
        PARSED_MESSAGE="${BASH_REMATCH[1]}"
        # Trim trailing spaces
        PARSED_MESSAGE="${PARSED_MESSAGE%"${PARSED_MESSAGE##*[![:space:]]}"}"
    fi
    return 0
}

load_state() {
    FAILURE_COUNT=0
    AUTH_PAUSED=0
    LAST_FAILURE_MSG=""
    LAST_LOGIN_TIME=""
    LAST_RESULT=""
    NM_POPUP_MODIFIED=0

    local state_file
    state_file="$(get_state_dir)/state.env"
    if [[ -f "$state_file" ]]; then
        # shellcheck disable=SC1090
        source "$state_file" 2>/dev/null || true
    fi
}

save_state() {
    ensure_dirs
    local state_file
    state_file="$(get_state_dir)/state.env"
    {
        printf 'FAILURE_COUNT=%q\n' "${FAILURE_COUNT:-0}"
        printf 'AUTH_PAUSED=%q\n' "${AUTH_PAUSED:-0}"
        printf 'LAST_FAILURE_MSG=%q\n' "${LAST_FAILURE_MSG:-}"
        printf 'LAST_LOGIN_TIME=%q\n' "${LAST_LOGIN_TIME:-}"
        printf 'LAST_RESULT=%q\n' "${LAST_RESULT:-}"
        printf 'NM_POPUP_MODIFIED=%q\n' "${NM_POPUP_MODIFIED:-0}"
    } > "$state_file"
    chmod 600 "$state_file" 2>/dev/null || true
}

record_auth_success() {
    local msg="${1:-Signed in}"
    load_state
    FAILURE_COUNT=0
    AUTH_PAUSED=0
    LAST_FAILURE_MSG=""
    LAST_LOGIN_TIME="$(date -Iseconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')"
    LAST_RESULT="LIVE: ${msg}"
    save_state
}

record_auth_failure() {
    local msg="${1:-Authentication rejected}"
    local max_failures="${2:-2}"
    load_state
    FAILURE_COUNT=$(( ${FAILURE_COUNT:-0} + 1 ))
    LAST_FAILURE_MSG="$msg"
    LAST_RESULT="REJECTED: ${msg}"
    if [[ "$FAILURE_COUNT" -ge "$max_failures" ]]; then
        AUTH_PAUSED=1
    fi
    save_state
}

clear_auth_pause() {
    load_state
    FAILURE_COUNT=0
    AUTH_PAUSED=0
    LAST_FAILURE_MSG=""
    save_state
}

has_secret_tool() {
    command -v secret-tool >/dev/null 2>&1 && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]
}

save_credentials() {
    local username="$1"
    local password="$2"
    local backend="${3:-auto}"
    ensure_dirs
    local cfg_dir cfg_file cred_file
    cfg_dir="$(get_config_dir)"
    cfg_file="${cfg_dir}/config"
    cred_file="${cfg_dir}/credentials"

    if [[ "$backend" == "auto" ]]; then
        if has_secret_tool; then
            backend="keyring"
        else
            backend="file"
        fi
    fi

    if [[ "$backend" == "keyring" ]]; then
        if printf '%s' "$password" | secret-tool store --label="IIITM Auto-Login ($username)" service "$KEYRING_SERVICE" username "$username" 2>/dev/null; then
            rm -f "$cred_file"
        else
            backend="file"
        fi
    fi

    if [[ "$backend" == "file" ]]; then
        umask 077
        printf '%s' "$password" > "$cred_file"
        chmod 600 "$cred_file"
    fi

    {
        printf 'CRED_BACKEND=%q\n' "$backend"
        printf 'USERNAME=%q\n' "$username"
    } > "$cfg_file"
    chmod 600 "$cfg_file" 2>/dev/null || true
}

load_credentials() {
    SAVED_USERNAME=""
    SAVED_PASSWORD=""
    CRED_BACKEND=""

    local cfg_dir cfg_file cred_file
    cfg_dir="$(get_config_dir)"
    cfg_file="${cfg_dir}/config"
    cred_file="${cfg_dir}/credentials"

    if [[ ! -f "$cfg_file" ]]; then
        return 1
    fi

    # shellcheck disable=SC1090
    source "$cfg_file" 2>/dev/null || return 1
    SAVED_USERNAME="${USERNAME:-}"
    if [[ -z "$SAVED_USERNAME" ]]; then
        return 1
    fi

    if [[ "${CRED_BACKEND:-file}" == "keyring" ]] && command -v secret-tool >/dev/null 2>&1; then
        SAVED_PASSWORD="$(secret-tool lookup service "$KEYRING_SERVICE" username "$SAVED_USERNAME" 2>/dev/null || true)"
        if [[ -n "$SAVED_PASSWORD" ]]; then
            return 0
        fi
    fi

    if [[ -f "$cred_file" ]]; then
        IFS= read -r SAVED_PASSWORD < "$cred_file" || true
        if [[ -n "$SAVED_PASSWORD" ]]; then
            return 0
        fi
    fi

    return 1
}

is_portal_reachable() {
    curl -sS --connect-timeout 2 --max-time 3 -o /dev/null "${PORTAL_BASE_URL}/httpclient.html" 2>/dev/null
}

is_captive_portal_active() {
    local resp code body
    resp="$(curl -sS --connect-timeout 3 --max-time 4 --max-redirs 0 -A "Microsoft NCSI" -w '\n%{http_code}' "$CONNECT_TEST_URL" 2>/dev/null)" || return 0
    code="${resp##*$'\n'}"
    body="${resp%$'\n'*}"
    if [[ "$code" != "200" ]] || [[ "$body" != "$CONNECT_TEST_EXPECTED" ]]; then
        return 0
    fi
    return 1
}

sophos_login_request() {
    local username="$1"
    local password="$2"
    local body resp
    body="$(build_sophos_form_body 191 "$username" "$password")"
    resp="$(curl -sS --connect-timeout 5 --max-time 10 -X POST \
        -H "Content-Type: application/x-www-form-urlencoded" \
        --data-raw "$body" \
        "${PORTAL_BASE_URL}/login.xml" 2>/dev/null)" || {
        PARSED_STATUS="NETWORK_ERROR"
        PARSED_MESSAGE="Failed to reach ${PORTAL_BASE_URL}/login.xml"
        return 1
    }
    parse_sophos_xml "$resp" || true
    return 0
}

sophos_logout_request() {
    local username="$1"
    local body resp
    body="$(build_sophos_form_body 193 "$username")"
    resp="$(curl -sS --connect-timeout 5 --max-time 10 -X POST \
        -H "Content-Type: application/x-www-form-urlencoded" \
        --data-raw "$body" \
        "${PORTAL_BASE_URL}/logout.xml" 2>/dev/null)" || {
        PARSED_STATUS="NETWORK_ERROR"
        PARSED_MESSAGE="Failed to reach ${PORTAL_BASE_URL}/logout.xml"
        return 1
    }
    parse_sophos_xml "$resp" || true
    return 0
}

_do_login_inner() {
    local force=0 quiet=0 retries=3 delay=3
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force|-f) force=1; shift ;;
            --quiet|-q) quiet=1; shift ;;
            --retries) retries="${2:-3}"; shift 2 ;;
            --delay) delay="${2:-3}"; shift 2 ;;
            *) shift ;;
        esac
    done

    if ! load_credentials; then
        local msg="No saved credentials found. Run install.sh or 'iiitm-autologin set-credentials'."
        log_msg "WARN" "$msg"
        [[ "$quiet" -eq 0 ]] && printf '%s\n' "$msg" >&2
        return 1
    fi

    load_state
    if [[ "${AUTH_PAUSED:-0}" -eq 1 ]] && [[ "$force" -eq 0 ]]; then
        local msg="Auto-login paused after repeated auth failures (${LAST_FAILURE_MSG}). Run 'iiitm-autologin set-credentials'."
        log_msg "WARN" "$msg"
        [[ "$quiet" -eq 0 ]] && printf '%s\n' "$msg"
        return 0
    fi

    local attempt
    for (( attempt = 1; attempt <= retries; attempt++ )); do
        if ! is_portal_reachable; then
            if [[ "$attempt" -lt "$retries" ]]; then
                sleep "$delay"
                continue
            fi
            local msg="Campus portal unreachable (off campus or network still offline)."
            log_msg "INFO" "$msg"
            [[ "$quiet" -eq 0 ]] && printf '%s\n' "$msg"
            return 0
        fi

        if [[ "$force" -eq 0 ]] && ! is_captive_portal_active; then
            local msg="Already authenticated (internet connectivity active)."
            log_msg "INFO" "$msg"
            [[ "$quiet" -eq 0 ]] && printf '%s\n' "$msg"
            return 0
        fi

        sophos_login_request "$SAVED_USERNAME" "$SAVED_PASSWORD"
        if [[ "$PARSED_STATUS" == "LIVE" ]]; then
            local ok_msg="${PARSED_MESSAGE:-Signed in as $SAVED_USERNAME}"
            record_auth_success "$ok_msg"
            log_msg "INFO" "Signed in (${SAVED_USERNAME}): ${ok_msg}"
            [[ "$quiet" -eq 0 ]] && printf 'Signed in: %s\n' "$ok_msg"
            return 0
        elif [[ "$PARSED_STATUS" == "LOGIN" ]]; then
            local err_msg="${PARSED_MESSAGE:-Credentials rejected by Sophos portal}"
            record_auth_failure "$err_msg" 2
            load_state
            if [[ "${AUTH_PAUSED:-0}" -eq 1 ]]; then
                log_msg "ERROR" "Login rejected (${err_msg}). Circuit breaker tripped; auto-login paused until credentials are updated."
            else
                log_msg "ERROR" "Login rejected (${err_msg}). Failure ${FAILURE_COUNT} of 2."
            fi
            [[ "$quiet" -eq 0 ]] && printf 'Login rejected: %s\n' "$err_msg" >&2
            return 1
        else
            log_msg "WARN" "Attempt ${attempt}/${retries} failed (${PARSED_STATUS}): ${PARSED_MESSAGE}"
            if [[ "$attempt" -lt "$retries" ]]; then
                sleep "$delay"
            else
                [[ "$quiet" -eq 0 ]] && printf 'Sign-in failed (%s): %s\n' "$PARSED_STATUS" "$PARSED_MESSAGE" >&2
                return 1
            fi
        fi
    done
}

do_login() {
    local quiet=0 arg
    for arg in "$@"; do
        [[ "$arg" == "--quiet" || "$arg" == "-q" ]] && quiet=1
    done

    ensure_dirs
    local lock_file rc=0
    lock_file="$(get_state_dir)/autologin.lock"

    exec 9>"$lock_file"
    if command -v flock >/dev/null 2>&1; then
        if ! flock -n 9; then
            local lock_msg="Another login attempt is already in progress; skipping."
            log_msg "INFO" "$lock_msg"
            [[ "$quiet" -eq 0 ]] && printf '%s\n' "$lock_msg"
            exec 9>&-
            return 0
        fi
    fi

    _do_login_inner "$@" || rc=$?
    exec 9>&-
    return "$rc"
}

do_logout() {
    if ! load_credentials; then
        printf 'No saved credentials found.\n' >&2
        return 1
    fi
    if ! is_portal_reachable; then
        printf 'Campus portal unreachable (off campus or offline).\n'
        return 0
    fi
    sophos_logout_request "$SAVED_USERNAME"
    log_msg "INFO" "Logout (${PARSED_STATUS}): ${PARSED_MESSAGE}"
    printf 'Logout (%s): %s\n' "$PARSED_STATUS" "$PARSED_MESSAGE"
}

do_set_credentials() {
    local username password
    read -r -p "Institute Username (e.g. imt_2022001): " username
    if [[ -z "${username// /}" ]]; then
        printf 'Username cannot be empty.\n' >&2
        return 1
    fi
    read -r -s -p "Institute Password (input hidden): " password
    printf '\n'
    if [[ -z "$password" ]]; then
        printf 'Password cannot be empty.\n' >&2
        return 1
    fi
    save_credentials "$username" "$password" "auto"
    clear_auth_pause
    log_msg "INFO" "Updated saved credentials for ${username}."
    printf 'Credentials saved (backend: %s) and circuit breaker reset.\n' "$CRED_BACKEND"
    if is_portal_reachable; then
        printf 'Testing sign-in...\n'
        do_login --force --retries 1
    fi
}

is_nm_popup_suppressed() {
    [[ -f "$NM_POPUP_CONF" ]]
}

do_toggle_popup() {
    if ! command -v nmcli >/dev/null 2>&1; then
        printf 'NetworkManager (nmcli) not found on this system; popup suppression only applies to NetworkManager.\n'
        return 1
    fi

    if is_nm_popup_suppressed; then
        printf 'NetworkManager captive-portal popup is currently SUPPRESSED (%s).\n' "$NM_POPUP_CONF"
        printf 'Restoring default behavior means NetworkManager will probe for portals and your desktop may open a browser on public Wi-Fi.\n'
        read -r -p "Restore NetworkManager default captive-portal checking? [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            sudo rm -f "$NM_POPUP_CONF"
            sudo systemctl reload NetworkManager 2>/dev/null || sudo nmcli general reload 2>/dev/null || true
            load_state
            NM_POPUP_MODIFIED=0
            save_state
            printf 'Restored NetworkManager default connectivity checks.\n'
        fi
    else
        printf 'Disabling NetworkManager captive-portal checks stops your desktop environment from popping open a browser on campus login.\n'
        printf 'Side effect: On public Wi-Fi (hotels/airports), open a browser tab manually to sign in.\n'
        read -r -p "Suppress NetworkManager captive-portal popup? (requires sudo) [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            printf '[connectivity]\nenabled=false\n' | sudo tee "$NM_POPUP_CONF" >/dev/null
            sudo systemctl reload NetworkManager 2>/dev/null || sudo nmcli general reload 2>/dev/null || true
            load_state
            NM_POPUP_MODIFIED=1
            save_state
            printf 'Suppressed NetworkManager captive-portal popup.\n'
        fi
    fi
}

do_status() {
    load_state
    printf '=== IIITM-AutoLogin Status ===\n'
    if load_credentials; then
        printf 'Saved User        : %s (backend: %s)\n' "$SAVED_USERNAME" "${CRED_BACKEND:-unknown}"
    else
        printf 'Saved User        : (none)\n'
    fi

    if command -v systemctl >/dev/null 2>&1; then
        local timer_state
        timer_state="$(systemctl --user is-active iiitm-autologin.timer 2>/dev/null || printf 'inactive')"
        printf 'Systemd Timer     : %s\n' "$timer_state"
    fi

    if is_portal_reachable; then
        printf 'Campus Portal     : Reachable\n'
        if is_captive_portal_active; then
            printf 'Internet Access   : Blocked by portal (not signed in)\n'
        else
            printf 'Internet Access   : Active (signed in)\n'
        fi
    else
        printf 'Campus Portal     : Unreachable (off campus or offline)\n'
    fi

    if [[ "${AUTH_PAUSED:-0}" -eq 1 ]]; then
        printf 'Auto-Login State  : PAUSED (%s)\n' "${LAST_FAILURE_MSG}"
    else
        printf 'Auto-Login State  : Active\n'
    fi

    if command -v nmcli >/dev/null 2>&1; then
        if is_nm_popup_suppressed; then
            printf 'NM Popup Suppress : ON (%s)\n' "$NM_POPUP_CONF"
        else
            printf 'NM Popup Suppress : OFF (NetworkManager default)\n'
        fi
    fi

    if [[ -n "${LAST_LOGIN_TIME:-}" ]]; then
        printf 'Last Sign-In      : %s (%s)\n' "$LAST_LOGIN_TIME" "$LAST_RESULT"
    fi
}

do_logs() {
    local log_file
    log_file="$(get_state_dir)/autologin.log"
    if [[ -f "$log_file" ]]; then
        tail -n 50 "$log_file"
    else
        printf '(no log entries yet)\n'
    fi
}

do_uninstall() {
    local installed_uninstall="${HOME}/.local/share/iiitm-autologin/uninstall.sh"
    if [[ -x "$installed_uninstall" ]]; then
        exec "$installed_uninstall"
    fi
    curl -fsSL "https://raw.githubusercontent.com/knowprasad/iiitm-autologin/main/linux/uninstall.sh" | bash
}

usage() {
    cat <<'EOF'
Usage: iiitm-autologin <command> [options]

Commands:
  login [--force] [--quiet]   Sign in if campus portal is blocking internet
  logout                      Sign out of campus firewall
  status                      Show portal, credential, and service status
  set-credentials             Update saved LDAP username and password
  toggle-popup                Toggle NetworkManager captive-portal popup suppression
  logs                        Show recent log entries
  uninstall                   Uninstall IIITM-AutoLogin and restore settings
  help                        Show this help message
EOF
}

main() {
    local cmd="${1:-status}"
    shift || true
    case "$cmd" in
        login) do_login "$@" ;;
        logout) do_logout "$@" ;;
        status) do_status "$@" ;;
        set-credentials) do_set_credentials "$@" ;;
        toggle-popup) do_toggle_popup "$@" ;;
        logs) do_logs "$@" ;;
        uninstall) do_uninstall "$@" ;;
        help|--help|-h) usage ;;
        *)
            printf 'Unknown command: %s\n\n' "$cmd" >&2
            usage >&2
            exit 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
