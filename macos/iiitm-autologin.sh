#!/usr/bin/env bash
# Bash 3.2 + BSD userland compatible core for macOS
set -euo pipefail

PORTAL_HOST="gateway.iiitm.ac.in"
PORTAL_PORT="8090"
PORTAL_BASE_URL="https://${PORTAL_HOST}:${PORTAL_PORT}"
CONNECT_TEST_URL="http://www.msftconnecttest.com/connecttest.txt"
CONNECT_TEST_EXPECTED="Microsoft Connect Test"
CAPTIVE_CONTROL_PLIST="/Library/Preferences/SystemConfiguration/com.apple.captive.control"
LAUNCH_AGENT_LABEL="in.ac.iiitm.autologin"
KEYCHAIN_SERVICE="iiitm-autologin"

get_config_dir() {
    printf '%s\n' "${IIITM_AUTOLOGIN_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/iiitm-autologin}"
}

get_state_dir() {
    printf '%s\n' "${IIITM_AUTOLOGIN_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/iiitm-autologin}"
}

get_launch_agent_plist() {
    printf '%s\n' "${HOME}/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"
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
        local size="0"
        size="$(wc -c < "$log_file" 2>/dev/null | tr -d '[:space:]' || printf '0')"
        if [[ -z "$size" ]]; then
            size="0"
        fi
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
                out="${out}${ch}"
                ;;
            *)
                printf -v hex '%%%02X' "'$ch"
                out="${out}${hex}"
                ;;
        esac
    done
    printf '%s' "$out"
}

current_epoch_ms() {
    printf '%s000' "$(date +%s)"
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

parse_sophos_xml() {
    local xml="${1:-}"
    PARSED_STATUS=""
    PARSED_MESSAGE=""

    if [[ -z "$xml" ]]; then
        PARSED_STATUS="PARSE_ERROR"
        PARSED_MESSAGE="Empty response from firewall"
        return 1
    fi

    local flat re_status re_msg
    flat="$(printf '%s' "$xml" | tr '\r\n' '  ')"
    re_status='<status>[[:space:]]*([^<]*[^[:space:]<])[[:space:]]*</status>'
    re_msg='<message>[[:space:]]*([^<]*)</message>'

    if [[ "$flat" =~ $re_status ]]; then
        PARSED_STATUS="${BASH_REMATCH[1]}"
    else
        PARSED_STATUS="PARSE_ERROR"
        PARSED_MESSAGE="Missing <status> tag in firewall response"
        return 1
    fi

    if [[ "$flat" =~ $re_msg ]]; then
        PARSED_MESSAGE="${BASH_REMATCH[1]}"
        PARSED_MESSAGE="${PARSED_MESSAGE%"${PARSED_MESSAGE##*[![:space:]]}"}"
    fi
    return 0
}

acquire_lock() {
    local lock_dir="$1"
    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
        return 0
    fi

    if [[ -f "${lock_dir}/pid" ]]; then
        local holder_pid=""
        IFS= read -r holder_pid < "${lock_dir}/pid" || true
        holder_pid="${holder_pid// /}"
        if [[ -n "$holder_pid" ]] && ! kill -0 "$holder_pid" 2>/dev/null; then
            rm -rf "$lock_dir" 2>/dev/null || true
            if mkdir "$lock_dir" 2>/dev/null; then
                printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
                return 0
            fi
        fi
    fi
    return 1
}

release_lock() {
    local lock_dir="$1"
    rm -rf "$lock_dir" 2>/dev/null || true
}

load_state() {
    FAILURE_COUNT=0
    AUTH_PAUSED=0
    LAST_FAILURE_MSG=""
    LAST_LOGIN_TIME=""
    LAST_RESULT=""
    MAC_POPUP_MODIFIED=0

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
        printf 'MAC_POPUP_MODIFIED=%q\n' "${MAC_POPUP_MODIFIED:-0}"
    } > "$state_file"
    chmod 600 "$state_file" 2>/dev/null || true
}

record_auth_success() {
    local msg="${1:-Signed in}"
    load_state
    FAILURE_COUNT=0
    AUTH_PAUSED=0
    LAST_FAILURE_MSG=""
    LAST_LOGIN_TIME="$(date '+%Y-%m-%dT%H:%M:%S%z' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S')"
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

has_mac_keychain() {
    command -v security >/dev/null 2>&1
}

save_credentials() {
    local username="$1"
    local password="$2"
    local backend="${3:-auto}"
    ensure_dirs
    local cfg_dir cfg_file cred_file sec_bin
    cfg_dir="$(get_config_dir)"
    cfg_file="${cfg_dir}/config"
    cred_file="${cfg_dir}/credentials"

    if [[ "$backend" == "auto" ]]; then
        if has_mac_keychain; then
            backend="keychain"
        else
            backend="file"
        fi
    fi

    if [[ "$backend" == "keychain" ]] && has_mac_keychain; then
        sec_bin="$(command -v security)"
        if "$sec_bin" add-generic-password -U -a "$username" -s "$KEYCHAIN_SERVICE" -w "$password" -T "$sec_bin" >/dev/null 2>&1; then
            rm -f "$cred_file"
        else
            backend="file"
        fi
    else
        backend="file"
    fi

    if [[ "$backend" == "file" ]]; then
        umask 077
        printf '%s' "$password" > "$cred_file"
        chmod 600 "$cred_file"
    fi

    CRED_BACKEND="$backend"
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

    if [[ "${CRED_BACKEND:-file}" == "keychain" ]] && has_mac_keychain; then
        SAVED_PASSWORD="$(security find-generic-password -a "$SAVED_USERNAME" -s "$KEYCHAIN_SERVICE" -w 2>/dev/null || true)"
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

xml_escape() {
    local s="${1:-}"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    s="${s//\"/&quot;}"
    s="${s//\'/&apos;}"
    printf '%s' "$s"
}

render_launch_agent_plist() {
    local bin_path="$1"
    local esc_bin esc_label
    esc_bin="$(xml_escape "$bin_path")"
    esc_label="$(xml_escape "$LAUNCH_AGENT_LABEL")"
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${esc_label}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>${esc_bin}</string>
        <string>login</string>
        <string>--quiet</string>
    </array>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>RunAtLoad</key>
    <true/>
    <key>StartInterval</key>
    <integer>900</integer>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>WatchPaths</key>
    <array>
        <string>/var/run/resolv.conf</string>
        <string>/Library/Preferences/SystemConfiguration/NetworkInterfaces.plist</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
EOF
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
        if [[ "$arg" == "--quiet" || "$arg" == "-q" ]]; then
            quiet=1
        fi
    done

    ensure_dirs
    local lock_dir rc=0
    lock_dir="$(get_state_dir)/autologin.lock.d"

    if ! acquire_lock "$lock_dir"; then
        local lock_msg="Another login attempt is already in progress; skipping."
        log_msg "INFO" "$lock_msg"
        [[ "$quiet" -eq 0 ]] && printf '%s\n' "$lock_msg"
        return 0
    fi

    _do_login_inner "$@" || rc=$?
    release_lock "$lock_dir"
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

is_mac_popup_suppressed() {
    if ! command -v defaults >/dev/null 2>&1; then
        return 1
    fi
    local val=""
    val="$(defaults read "$CAPTIVE_CONTROL_PLIST" Active 2>/dev/null || true)"
    [[ "$val" == "0" || "$val" == "false" || "$val" == "FALSE" ]]
}

do_toggle_popup() {
    if ! command -v defaults >/dev/null 2>&1; then
        printf 'macOS defaults command not found on this system.\n' >&2
        return 1
    fi

    if is_mac_popup_suppressed; then
        printf 'macOS Captive Network Assistant popup is currently SUPPRESSED.\n'
        printf 'Restoring default behavior means macOS will auto-open its Captive Network Assistant window on restricted Wi-Fi.\n'
        read -r -p "Restore macOS default captive-portal popup? (requires sudo) [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            sudo defaults delete "$CAPTIVE_CONTROL_PLIST" Active 2>/dev/null || sudo defaults write "$CAPTIVE_CONTROL_PLIST" Active -bool true
            load_state
            MAC_POPUP_MODIFIED=0
            save_state
            printf 'Restored macOS default captive-portal checking.\n'
        fi
    else
        printf 'Disabling macOS Captive Network Assistant stops macOS from popping open its login helper or hijacking restored browser tabs.\n'
        printf 'Side effect: On public Wi-Fi (hotels/airports), open a browser tab manually (e.g. http://neverssl.com) to sign in.\n'
        read -r -p "Suppress macOS Captive Network Assistant popup? (requires sudo) [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            sudo defaults write "$CAPTIVE_CONTROL_PLIST" Active -bool false
            load_state
            MAC_POPUP_MODIFIED=1
            save_state
            printf 'Suppressed macOS Captive Network Assistant popup.\n'
        fi
    fi
}

do_status() {
    load_state
    printf '=== IIITM-AutoLogin Status (macOS) ===\n'
    if load_credentials; then
        printf 'Saved User        : %s (backend: %s)\n' "$SAVED_USERNAME" "${CRED_BACKEND:-unknown}"
    else
        printf 'Saved User        : (none)\n'
    fi

    local plist_path
    plist_path="$(get_launch_agent_plist)"
    if [[ -f "$plist_path" ]]; then
        printf 'LaunchAgent       : Installed (%s)\n' "$LAUNCH_AGENT_LABEL"
    else
        printf 'LaunchAgent       : Not installed\n'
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

    if command -v defaults >/dev/null 2>&1; then
        if is_mac_popup_suppressed; then
            printf 'CNA Popup Suppress: ON (Active = false)\n'
        else
            printf 'CNA Popup Suppress: OFF (macOS default)\n'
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
    printf 'Running inline macOS uninstall...\n'
    local plist_path
    plist_path="$(get_launch_agent_plist)"
    if command -v launchctl >/dev/null 2>&1 && [[ -f "$plist_path" ]]; then
        launchctl bootout "gui/$(id -u)" "$plist_path" >/dev/null 2>&1 || launchctl unload "$plist_path" >/dev/null 2>&1 || true
    fi
    rm -f "$plist_path"
    if is_mac_popup_suppressed; then
        read -r -p "Restore macOS default captive-portal popup? (requires sudo) [Y/n] " ans
        if [[ ! "$ans" =~ ^[Nn] ]]; then
            sudo defaults delete "$CAPTIVE_CONTROL_PLIST" Active 2>/dev/null || sudo defaults write "$CAPTIVE_CONTROL_PLIST" Active -bool true
        fi
    fi
    if load_credentials && [[ "${CRED_BACKEND:-}" == "keychain" ]] && has_mac_keychain; then
        security delete-generic-password -a "$SAVED_USERNAME" -s "$KEYCHAIN_SERVICE" >/dev/null 2>&1 || true
    fi
    rm -f "${HOME}/.local/bin/iiitm-autologin"
    rm -rf "${HOME}/.local/share/iiitm-autologin" "$(get_config_dir)" "$(get_state_dir)"
    printf '[OK] Uninstall complete.\n'
}

usage() {
    cat <<'EOF'
Usage: iiitm-autologin <command> [options]

Commands:
  login [--force] [--quiet]   Sign in if campus portal is blocking internet
  logout                      Sign out of campus firewall
  status                      Show portal, Keychain, and LaunchAgent status
  set-credentials             Update saved LDAP username and password
  toggle-popup                Toggle macOS Captive Network Assistant popup suppression
  logs                        Show recent log entries
  uninstall                   Uninstall IIITM-AutoLogin and restore macOS settings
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
