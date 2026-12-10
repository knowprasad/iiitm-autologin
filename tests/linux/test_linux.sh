#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
LINUX_DIR="${REPO_ROOT}/linux"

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

printf 'Running Linux automated tests...\n'

# 1. Verify no CRLF (\r) bytes in any .sh file under root, linux/, or tests/linux/
for f in "${REPO_ROOT}/install.sh" "${REPO_ROOT}/uninstall.sh" "${LINUX_DIR}/"*.sh "${SCRIPT_DIR}/"*.sh; do
    if LC_ALL=C grep -q $'\r' "$f"; then
        assert_true "false" "No CRLF in ${f#${REPO_ROOT}/}"
    else
        assert_true "true" "No CRLF in ${f#${REPO_ROOT}/}"
    fi
done

# 2. bash -n syntax check on all Linux scripts
for f in "${REPO_ROOT}/install.sh" "${REPO_ROOT}/uninstall.sh" "${LINUX_DIR}/iiitm-autologin.sh" "${LINUX_DIR}/install.sh" "${LINUX_DIR}/uninstall.sh"; do
    if bash -n "$f"; then
        assert_true "true" "bash -n syntax check clean for ${f#${REPO_ROOT}/}"
    else
        assert_true "false" "bash -n syntax check clean for ${f#${REPO_ROOT}/}"
    fi
done

# Source core library
# shellcheck disable=SC1091
source "${LINUX_DIR}/iiitm-autologin.sh"

# 3. format_sophos_username
assert_eq "$(format_sophos_username "imt_2022001")" "imt_2022001" "Plain username unchanged"
assert_eq "$(format_sophos_username "o'connor")" "o''connor" "Single quote doubled in username"
assert_eq "$(format_sophos_username "a'b'c")" "a''b''c" "Multiple single quotes doubled in username"

# 4. url_encode
assert_eq "$(url_encode "p&w=+%#' 1")" "p%26w%3D%2B%25%23%27%201" "url_encode encodes special characters accurately"

# 5. build_sophos_form_body (login & logout)
login_body="$(build_sophos_form_body 191 "o'connor" "p&w=+%#' 1" "1700000000000")"
assert_eq "$login_body" "mode=191&username=o%27%27connor&password=p%26w%3D%2B%25%23%27%201&a=1700000000000&producttype=0" "Login form body matches Windows implementation byte-for-byte"

logout_body="$(build_sophos_form_body 193 "imt_2022001" "ignored" "1700000000001")"
assert_eq "$logout_body" "mode=193&username=imt_2022001&a=1700000000001&producttype=0" "Logout form body omits password"

# 6. parse_sophos_xml
parse_sophos_xml '<?xml version="1.0"?><requestresponse><status>LIVE</status><message>Signed in as imt_2022001</message></requestresponse>'
assert_eq "$PARSED_STATUS" "LIVE" "Parsed LIVE status"
assert_eq "$PARSED_MESSAGE" "Signed in as imt_2022001" "Parsed LIVE message"

parse_sophos_xml '<requestresponse><status>LOGIN</status><message>Invalid user name/password.</message></requestresponse>'
assert_eq "$PARSED_STATUS" "LOGIN" "Parsed LOGIN rejection status"
assert_eq "$PARSED_MESSAGE" "Invalid user name/password." "Parsed LOGIN rejection message"

if parse_sophos_xml '<html><body>502 Bad Gateway</body></html>'; then
    assert_true "false" "HTML response returns non-zero and PARSE_ERROR"
else
    assert_eq "$PARSED_STATUS" "PARSE_ERROR" "HTML response returns PARSE_ERROR"
fi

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

record_auth_failure "Fail A" 2
record_auth_failure "Fail B" 2
clear_auth_pause
load_state
assert_eq "$FAILURE_COUNT" "0" "clear_auth_pause resets FAILURE_COUNT to 0"
assert_eq "$AUTH_PAUSED" "0" "clear_auth_pause clears AUTH_PAUSED"

# 8. File credential save/load round-trip (including special chars in password)
secret_pw='P@ss$w0rd'\''" &!#1'
save_credentials "imt_2022001" "$secret_pw" "file"
load_credentials
assert_eq "$SAVED_USERNAME" "imt_2022001" "Loaded username matches"
assert_eq "$SAVED_PASSWORD" "$secret_pw" "Loaded password matches with special characters"

# 9. Single-instance lock present in do_login
if grep -q 'flock -n' "${LINUX_DIR}/iiitm-autologin.sh"; then
    assert_true "true" "linux/iiitm-autologin.sh uses flock -n single-instance lock"
else
    assert_true "false" "linux/iiitm-autologin.sh uses flock -n single-instance lock"
fi

printf '\nLinux Test Summary: %d passed, %d failed\n' "$passed" "$failed"
if [[ "$failed" -gt 0 ]]; then
    exit 1
fi
exit 0
