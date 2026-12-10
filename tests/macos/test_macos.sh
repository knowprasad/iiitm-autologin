#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MACOS_DIR="${REPO_ROOT}/macos"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

export IIITM_AUTOLOGIN_CONFIG_DIR="${TMP_ROOT}/config"
export IIITM_AUTOLOGIN_STATE_DIR="${TMP_ROOT}/state"

passed=0
failed=0

assert_eq() {
    local actual="$1"
    local expected="$2"
    local msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        printf '  [PASS] %s\n' "$msg"
        passed=$((passed + 1))
    else
        printf '  [FAIL] %s (Expected: '\''%s'\'', Actual: '\''%s'\'')\n' "$msg" "$expected" "$actual"
        failed=$((failed + 1))
    fi
}

assert_true() {
    local cond="$1"
    local msg="$2"
    if eval "$cond"; then
        printf '  [PASS] %s\n' "$msg"
        passed=$((passed + 1))
    else
        printf '  [FAIL] %s\n' "$msg"
        failed=$((failed + 1))
    fi
}

printf 'Running macOS automated tests...\n'

# 1. Verify no CRLF (\r) bytes in root Unix scripts, macos/*.sh, or tests/macos/*.sh
for f in "${REPO_ROOT}/install.sh" "${REPO_ROOT}/uninstall.sh" "${MACOS_DIR}/"*.sh "${SCRIPT_DIR}/"*.sh; do
    if LC_ALL=C grep -q $'\r' "$f"; then
        assert_true "false" "No CRLF in ${f#${REPO_ROOT}/}"
    else
        assert_true "true" "No CRLF in ${f#${REPO_ROOT}/}"
    fi
done

# 2. bash -n syntax check on all macOS & universal scripts
for f in "${REPO_ROOT}/install.sh" "${REPO_ROOT}/uninstall.sh" "${MACOS_DIR}/iiitm-autologin.sh" "${MACOS_DIR}/install.sh" "${MACOS_DIR}/uninstall.sh"; do
    if bash -n "$f"; then
        assert_true "true" "bash -n syntax check clean for ${f#${REPO_ROOT}/}"
    else
        assert_true "false" "bash -n syntax check clean for ${f#${REPO_ROOT}/}"
    fi
done

# 3. Static guard: ensure no GNU-only commands leaked into macos/*.sh
for f in "${MACOS_DIR}/"*.sh; do
    if grep -Eq 'date -I|date \+%s%3N|\bflock\b|grep -P|sed -r' "$f"; then
        assert_true "false" "No GNU-only flags in ${f#${REPO_ROOT}/}"
    else
        assert_true "true" "No GNU-only flags in ${f#${REPO_ROOT}/}"
    fi
done

# Source macOS core library
# shellcheck disable=SC1091
source "${MACOS_DIR}/iiitm-autologin.sh"

# 4. format_sophos_username, url_encode, build_sophos_form_body
assert_eq "$(format_sophos_username "imt_2022001")" "imt_2022001" "Plain username unchanged"
assert_eq "$(format_sophos_username "o'connor")" "o''connor" "Single quote doubled in username"
assert_eq "$(url_encode "p&w=+%#' 1")" "p%26w%3D%2B%25%23%27%201" "url_encode encodes special chars"

login_body="$(build_sophos_form_body 191 "o'connor" "p&w=+%#' 1" "1700000000000")"
assert_eq "$login_body" "mode=191&username=o%27%27connor&password=p%26w%3D%2B%25%23%27%201&a=1700000000000&producttype=0" "Login form body matches Windows and Linux byte-for-byte"

logout_body="$(build_sophos_form_body 193 "imt_2022001" "ignored" "1700000000001")"
assert_eq "$logout_body" "mode=193&username=imt_2022001&a=1700000000001&producttype=0" "Logout form body omits password"

# 5. parse_sophos_xml (Bash 3.2 regex style)
parse_sophos_xml '<?xml version="1.0"?><requestresponse><status>LIVE</status><message>Signed in as imt_2022001</message></requestresponse>'
assert_eq "$PARSED_STATUS" "LIVE" "Parsed LIVE status"
assert_eq "$PARSED_MESSAGE" "Signed in as imt_2022001" "Parsed LIVE message"

parse_sophos_xml '<requestresponse><status>LOGIN</status><message>Invalid user name/password.</message></requestresponse>'
assert_eq "$PARSED_STATUS" "LOGIN" "Parsed LOGIN rejection status"
assert_eq "$PARSED_MESSAGE" "Invalid user name/password." "Parsed LOGIN rejection message"

if parse_sophos_xml '<html><body>502 Bad Gateway</body></html>'; then
    assert_true "false" "HTML response returns PARSE_ERROR"
else
    assert_eq "$PARSED_STATUS" "PARSE_ERROR" "HTML response returns PARSE_ERROR"
fi

# 6. Atomic mkdir single-instance lock & stale-PID recovery
ensure_dirs
test_lock="$(get_state_dir)/autologin.lock.d"
if acquire_lock "$test_lock"; then
    assert_true "true" "acquire_lock succeeds when unlocked"
else
    assert_true "false" "acquire_lock succeeds when unlocked"
fi

if acquire_lock "$test_lock"; then
    assert_true "false" "acquire_lock rejects second lock while live PID holds it"
else
    assert_true "true" "acquire_lock rejects second lock while live PID holds it"
fi

# Verify do_login skips cleanly while lock is held
save_credentials "imt_2022001" "testpass" "file"
do_login --quiet --retries 1
assert_eq "$?" "0" "do_login returns 0 when lock is already held"
if grep -q 'already in progress' "$(get_state_dir)/autologin.log"; then
    assert_true "true" "do_login logs single-instance skip message"
else
    assert_true "false" "do_login logs single-instance skip message"
fi

# Stale PID recovery (PID 999999 does not exist)
printf '999999\n' > "${test_lock}/pid"
if acquire_lock "$test_lock"; then
    assert_true "true" "acquire_lock recovers stale lock from dead PID"
else
    assert_true "false" "acquire_lock recovers stale lock from dead PID"
fi
release_lock "$test_lock"
assert_true "[[ ! -d '$test_lock' ]]" "release_lock removes lock directory"

# 7. Circuit-breaker state transitions
record_auth_failure "Bad pass 1" 2
load_state
assert_eq "$FAILURE_COUNT" "1" "1st failure increments FAILURE_COUNT to 1"
assert_eq "$AUTH_PAUSED" "0" "1st failure does not pause auto-login"

record_auth_failure "Bad pass 2" 2
load_state
assert_eq "$FAILURE_COUNT" "2" "2nd failure increments FAILURE_COUNT to 2"
assert_eq "$AUTH_PAUSED" "1" "2nd failure trips AUTH_PAUSED circuit breaker"

record_auth_success "Signed in"
load_state
assert_eq "$FAILURE_COUNT" "0" "record_auth_success resets FAILURE_COUNT to 0"
assert_eq "$AUTH_PAUSED" "0" "record_auth_success clears AUTH_PAUSED"

# 8. Credential round-trip: file backend + mocked macOS Keychain (`security` CLI)
secret_pw='P@ss$w0rd'\''" &!#1'
save_credentials "imt_2022001" "$secret_pw" "file"
load_credentials
assert_eq "$CRED_BACKEND" "file" "File backend recorded in config"
assert_eq "$SAVED_USERNAME" "imt_2022001" "File backend username round-trip"
assert_eq "$SAVED_PASSWORD" "$secret_pw" "File backend password round-trip"

MOCK_BIN="${TMP_ROOT}/mockbin"
MOCK_KC="${TMP_ROOT}/mock_keychain.txt"
mkdir -p "$MOCK_BIN"
cat > "${MOCK_BIN}/security" <<EOF
#!/usr/bin/env bash
cmd="\$1"; shift
case "\$cmd" in
    add-generic-password)
        while [[ \$# -gt 0 ]]; do
            case "\$1" in
                -w) printf '%s' "\$2" > "${MOCK_KC}"; shift 2 ;;
                -U) shift ;;
                -a|-s|-T) shift 2 ;;
                *) shift ;;
            esac
        done
        exit 0
        ;;
    find-generic-password)
        if [[ -f "${MOCK_KC}" ]]; then
            cat "${MOCK_KC}"
            exit 0
        fi
        exit 44
        ;;
    delete-generic-password)
        rm -f "${MOCK_KC}"
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "${MOCK_BIN}/security"

OLD_PATH="$PATH"
export PATH="${MOCK_BIN}:$PATH"
save_credentials "imt_2022001" "$secret_pw" "auto"
load_credentials
export PATH="$OLD_PATH"

assert_eq "$CRED_BACKEND" "keychain" "Auto backend selects macOS Keychain when security CLI is present"
assert_eq "$SAVED_USERNAME" "imt_2022001" "Keychain backend username round-trip"
assert_eq "$SAVED_PASSWORD" "$secret_pw" "Keychain backend password round-trip"
assert_true "[[ ! -f '$(get_config_dir)/credentials' ]]" "Keychain backend removes plaintext fallback file"

# 9. LaunchAgent plist generation check
plist_xml="$(render_launch_agent_plist "/Users/student/.local/bin/iiitm-autologin")"
assert_true "[[ \"\$plist_xml\" == *'<string>in.ac.iiitm.autologin</string>'* ]]" "LaunchAgent plist sets Label"
assert_true "[[ \"\$plist_xml\" == *'<string>Aqua</string>'* ]]" "LaunchAgent plist restricts to Aqua GUI session"
assert_true "[[ \"\$plist_xml\" == *'<string>/var/run/resolv.conf</string>'* ]]" "LaunchAgent plist watches resolv.conf"
assert_true "[[ \"\$plist_xml\" == *'NetworkInterfaces.plist'* ]]" "LaunchAgent plist watches NetworkInterfaces.plist"

printf '\nmacOS Test Summary: %d passed, %d failed\n' "$passed" "$failed"
if [[ "$failed" -gt 0 ]]; then
    exit 1
fi
exit 0
