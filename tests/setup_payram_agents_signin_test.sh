#!/usr/bin/env bash
# Tests setup_payram_agents.sh sign-in (signin_with_password) against a fake
# PayRam: a member without two-factor sign-in is signed in as before, and a
# two-factor reply, a reply without tokens or a refused password never saves
# tokens or prints "Signed in.". Also the first sign-up (cmd_setup): it sends the
# setup key, never on a command line, deletes it once the account exists and
# makes its own agent key. No network is touched: curl in this test
# answers from files. Run it as a regular user, on bash 3.2 and 5:
#
#   bash tests/setup_payram_agents_signin_test.sh
#   BASH_BIN=/bin/bash bash tests/setup_payram_agents_signin_test.sh
#
# The no-terminal case runs only where /dev/tty can't be opened (CI, a piped
# run); in an interactive terminal it is skipped so the test never prompts.
set -u

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
AGENTS_SCRIPT="${AGENTS_SCRIPT:-$REPO_DIR/setup_payram_agents.sh}"
BASH_BIN="${BASH_BIN:-bash}"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# setup_payram_agents.sh ends by calling main; a copy without that line can be sourced.
if [[ "$(grep -v '^[[:space:]]*$' "$AGENTS_SCRIPT" | tail -1)" != 'main "$@"' ]]; then
  echo "$AGENTS_SCRIPT no longer ends with 'main \"\$@\"'; update this test."
  exit 1
fi
LIB="$WORK_DIR/setup_payram_agents_functions.sh"
sed '/^main "\$@"$/d' "$AGENTS_SCRIPT" > "$LIB"

# curl answers like `curl -s -w "\n%{http_code}"`: the body, a newline, the
# status. The reply for a path is $WORK_DIR/<case>/reply-<name>: first line
# the status, the rest the body. Every call is recorded.
FAKE_BIN="$WORK_DIR/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'EOF'
#!/usr/bin/env bash
url=""
for arg in "$@"; do [[ "$arg" == http* ]] && url="$arg"; done
echo "$url" >> "$CASE_DIR/calls"
echo "$*" >> "$CASE_DIR/args"
[[ "$*" == *"-K -"* ]] && cat >> "$CASE_DIR/stdin"
# A change behind the app code: taken with the grant g-1, refused without.
if [[ "$url" == */api/v1/wallets/hot ]]; then
  if [[ "$*" == *"Two-Factor-Grant: g-1"* ]]; then printf '{"saved":true}\n200'; else printf '{"error":{"code":"TWO_FACTOR_CODE_REQUIRED"}}\n403'; fi
  exit 0
fi
case "$url" in
  */api/v1/system/site-url)
    if [[ "$*" == *"-X POST"* ]]; then reply="$CASE_DIR/reply-site-url-post"; else printf '{"siteUrl":null}\n200'; exit 0; fi ;;
  */api/v1/signin/two-factor) reply="$CASE_DIR/reply-two-factor" ;;
  */api/v1/signin) reply="$CASE_DIR/reply-signin" ;;
  */api/v1/member/root/exist) reply="$CASE_DIR/reply-root-exist" ;;
  */api/v1/signup) reply="$CASE_DIR/reply-signup" ;;
  */api/v1/member/agent-keys) reply="$CASE_DIR/reply-agent-keys" ;;
  */api/v1/external-platform) reply="$CASE_DIR/reply-project" ;;
  *) reply="" ;;
esac
if [[ -z "$reply" || ! -f "$reply" ]]; then printf '{}\n404'; exit 0; fi
printf '%s\n%s' "$(sed '1d' "$reply")" "$(head -1 "$reply")"
EOF
chmod +x "$FAKE_BIN/curl"

PASSED=0
FAILED=0
CASE=""
CASE_DIR=""
RC=0
pass() { PASSED=$((PASSED + 1)); }
fail() {
  FAILED=$((FAILED + 1))
  echo "FAIL [$CASE] $*"
}

new_case() {
  CASE="$1"
  CASE_DIR="$WORK_DIR/$CASE"
  mkdir -p "$CASE_DIR"
  : > "$CASE_DIR/calls"
}

# reply NAME STATUS BODY: what the fake PayRam answers on that path.
reply() { printf '%s\n%s\n' "$2" "$3" > "$CASE_DIR/reply-$1"; }

# run_signin: signs in as merchant@example.com in a shell that sourced the
# script (so set -euo pipefail applies, as in a real run); sets RC.
run_signin() {
  RC=0
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
    source "$1"
    PAYRAM_API_URL="http://payram.test"
    TOKEN_FILE="$2/tokens.env"
    troubleshoot() { :; }
    signin_with_password "merchant@example.com" "correct horse"
  ' run_signin "$LIB" "$CASE_DIR" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}

out_has() { grep -qF -- "$1" "$CASE_DIR/out"; }
no_tokens_saved() { [[ ! -e "$CASE_DIR/tokens.env" ]]; }

# --- Without two-factor sign-in: signed in, tokens saved ---
new_case no_two_factor
reply signin 200 '{"accessToken":"acc-1","refreshToken":"ref-1","customer_id":"cust-1","email":"merchant@example.com"}'
run_signin
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
out_has "Signed in." && pass || fail "no 'Signed in.'"
grep -qF 'ACCESS_TOKEN="acc-1"' "$CASE_DIR/tokens.env" 2>/dev/null && pass || fail "access token not saved"
grep -qF 'REFRESH_TOKEN="ref-1"' "$CASE_DIR/tokens.env" 2>/dev/null && pass || fail "refresh token not saved"
grep -q 'two-factor' "$CASE_DIR/calls" && fail "called /signin/two-factor without being asked" || pass

# --- Two-factor sign-in on, no terminal to ask on: says how, saves nothing ---
if (exec </dev/tty) 2>/dev/null; then
  echo "SKIP [two_factor_no_terminal]: /dev/tty is available here; run without a terminal (CI) to cover it"
else
  new_case two_factor_no_terminal
  reply signin 200 '{"status":"two_factor_required","twoFactorToken":"step-1"}'
  run_signin
  [[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
  out_has "two-factor sign-in on" && pass || fail "no two-factor message: $(cat "$CASE_DIR/out")"
  out_has "signin" && pass || fail "does not say how to sign in"
  out_has "Signed in." && fail "printed 'Signed in.' without tokens" || pass
  no_tokens_saved && pass || fail "saved tokens: $(cat "$CASE_DIR/tokens.env")"
  grep -q 'two-factor' "$CASE_DIR/calls" && fail "sent a code it never asked for" || pass
fi

# --- A 200 without tokens: an error, not a silent exit or empty tokens ---
new_case reply_without_tokens
reply signin 200 '{"status":"ok"}'
run_signin
[[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
out_has "Sign-in returned no tokens" && pass || fail "no message (silent exit under set -e?): $(cat "$CASE_DIR/out")"
no_tokens_saved && pass || fail "saved empty tokens"

# --- Wrong password: the server's answer is shown, nothing saved ---
new_case wrong_password
reply signin 401 '{"message":"invalid email or password"}'
run_signin
[[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
out_has "Sign-in failed (HTTP 401)" && pass || fail "no failure message: $(cat "$CASE_DIR/out")"
no_tokens_saved && pass || fail "saved tokens after a refused password"

# run_api METHOD PATH: one api call with saved tokens; output in out, sets RC.
run_api() {
  RC=0
  printf 'ACCESS_TOKEN="acc-1"\n' > "$CASE_DIR/tokens.env"
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
    source "$1"
    PAYRAM_API_URL="http://payram.test"
    TOKEN_FILE="$2/tokens.env"
    api "$3" "$4" "{}" true
  ' run_api "$LIB" "$CASE_DIR" "$1" "$2" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}

# --- A change behind the app code goes through on the saved grant ---
new_case grant_sent
printf 'g-1\n' > "$CASE_DIR/two-factor-grant.env"
run_api POST /api/v1/wallets/hot
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC"
out_has '"saved":true' && pass || fail "not taken with the grant: $(cat "$CASE_DIR/out")"
grep -q 'Authorization: Bearer acc-1' "$CASE_DIR/args" && pass || fail "no session sent"

# --- Without a terminal, a refusal goes to the caller and a stale grant is dropped ---
if (exec </dev/tty) 2>/dev/null; then
  echo "SKIP [code_refused_no_terminal]: /dev/tty is available here; run without a terminal (CI) to cover it"
else
  new_case code_refused_no_terminal
  printf 'g-old\n' > "$CASE_DIR/two-factor-grant.env"
  run_api POST /api/v1/wallets/hot
  [[ "$RC" -eq 0 ]] && pass || fail "exit $RC"
  out_has 'TWO_FACTOR_CODE_REQUIRED' && pass || fail "refusal not passed on: $(cat "$CASE_DIR/out")"
  [[ ! -e "$CASE_DIR/two-factor-grant.env" ]] && pass || fail "stale grant kept"
  [[ "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" == "1" ]] && pass || fail "sent again without a code"
fi

# --- A call without a session is sent as before ---
new_case no_session
RC=0
PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
  source "$1"
  PAYRAM_API_URL="http://payram.test"
  TOKEN_FILE="$2/tokens.env"
  api POST /api/v1/signin "{}" false
' run_api "$LIB" "$CASE_DIR" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
grep -q 'Authorization' "$CASE_DIR/args" && fail "sent a session it was told not to" || pass

# ensure_config: a 403 on the server-URL change says why. A fresh authenticator
# code (any TWO_FACTOR_* code) is not "not root"; "not root" stays for a real
# permission refusal.
run_ensure_config() {
  RC=0
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
    source "$1"
    PAYRAM_API_URL="http://payram.test"
    TOKEN_FILE="$2/tokens.env"
    ensure_token() { return 0; }
    ensure_config
  ' run_ensure_config "$LIB" "$CASE_DIR" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}

if (exec </dev/tty) 2>/dev/null; then
  echo "SKIP [config_403_code_required]: /dev/tty is available here; run without a terminal (CI) to cover it"
else
  new_case config_403_code_required
  reply site-url-post 403 '{"error":{"code":"TWO_FACTOR_CODE_REQUIRED"}}'
  run_ensure_config
  [[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
  out_has "fresh authenticator code is required" && pass || fail "no authenticator message: $(cat "$CASE_DIR/out")"
  out_has "not root" && fail "called a 2FA step-up 'not root': $(cat "$CASE_DIR/out")" || pass
fi

new_case config_403_other_two_factor_code
reply site-url-post 403 '{"error":{"code":"TWO_FACTOR_CODE_INVALID"}}'
run_ensure_config
[[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
out_has "fresh authenticator code is required" && pass || fail "no authenticator message: $(cat "$CASE_DIR/out")"
out_has "not root" && fail "called a 2FA refusal 'not root': $(cat "$CASE_DIR/out")" || pass

new_case config_403_not_root
reply site-url-post 403 '{"error":{"code":"FORBIDDEN"}}'
run_ensure_config
[[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
out_has "not root" && pass || fail "lost the permission message: $(cat "$CASE_DIR/out")"
out_has "authenticator" && fail "a plain refusal blamed the authenticator: $(cat "$CASE_DIR/out")" || pass

# --- First sign-up (cmd_setup) ---

SETUP_KEY="pr_setup_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
AGENT_KEY="pr_agent_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

# run_setup_cmd: cmd_setup with PAYRAM_INFO_DIR=$CASE_DIR/info; sets RC.
run_setup_cmd() {
  RC=0
  mkdir -p "$CASE_DIR/info"
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
    set -euo pipefail
    source "$1"
    PAYRAM_API_URL="http://payram.test"
    PAYRAM_INFO_DIR="$2/info"
    TOKEN_FILE="$PAYRAM_INFO_DIR/headless-tokens.env"
    AGENT_KEY_FILE="$PAYRAM_INFO_DIR/agent-key.env"
    SETUP_KEY_FILE="$PAYRAM_INFO_DIR/setup-key"
    CREDENTIALS_FILE="$PAYRAM_INFO_DIR/root-credentials.env"
    PAYRAM_EMAIL="owner@example.com"
    PAYRAM_PASSWORD="Correct-horse-1"
    troubleshoot() { :; }
    ensure_setup_mode() { return 0; }
    cmd_setup
  ' run_setup_cmd "$LIB" "$CASE_DIR" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}
# signup_args: the curl arguments of the sign-up call.
signup_args() { grep -F '/api/v1/signup' "$CASE_DIR/args" || true; }
with_setup_key_file() {
  mkdir -p "$CASE_DIR/info"
  printf '%s\n' "$SETUP_KEY" > "$CASE_DIR/info/setup-key"
  chmod 600 "$CASE_DIR/info/setup-key"
}
fresh_server() {
  reply root-exist 200 '{"exist":false,"setupKeyRequired":true}'
  reply signup 201 '{"accessToken":"acc-1","refreshToken":"ref-1","email":"owner@example.com"}'
  reply project 201 '{"id":1,"name":"Default Project"}'
}

# --- Sends the setup key, makes and saves its agent key, deletes the setup key ---
new_case signup_with_setup_key
with_setup_key_file
fresh_server
reply agent-keys 201 "{\"agentKey\":{\"id\":7,\"name\":\"Installer agent\",\"keyPrefix\":\"pr_agent_BBBB\",\"access\":\"setup\"},\"key\":\"$AGENT_KEY\",\"note\":\"Copy this key now\"}"
run_setup_cmd
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
grep -qF "PayRam-Setup-Key: $SETUP_KEY" "$CASE_DIR/stdin" && pass || fail "sign-up sent without the setup key"
grep -qF "$SETUP_KEY" "$CASE_DIR/args" && fail "the setup key is on a command line" || pass
out_has "$SETUP_KEY" && fail "printed the setup key" || pass
[[ ! -e "$CASE_DIR/info/setup-key" ]] && pass || fail "setup key kept after the account was created"
grep -qF "PAYRAM_AGENT_KEY=\"$AGENT_KEY\"" "$CASE_DIR/info/agent-key.env" 2>/dev/null && pass || fail "agent key not saved"
[[ "$(ls -l "$CASE_DIR/info/agent-key.env" 2>/dev/null | cut -c1-10)" == "-rw-------" ]] && pass || fail "agent-key.env is not mode 600"
grep -F '/api/v1/member/agent-keys' "$CASE_DIR/args" | grep -qF 'Authorization: Bearer acc-1' && pass || fail "agent key not made with the new session"
grep -F '/api/v1/member/agent-keys' "$CASE_DIR/args" | grep -qF '"access":"setup","expiresInDays":30' && pass || fail "agent key not asked with setup access for 30 days"
out_has "Agent key saved to: $CASE_DIR/info/agent-key.env" && pass || fail "does not say where the agent key is"
out_has "30 days" && out_has "password" && pass || fail "does not say what the agent key can do and when it stops"
out_has "$AGENT_KEY" && fail "printed the agent key" || pass
grep -qF 'ACCESS_TOKEN="acc-1"' "$CASE_DIR/info/headless-tokens.env" 2>/dev/null && pass || fail "session not saved"

# --- PayRam without agent keys (404): carries on with the session ---
new_case signup_agent_keys_404
with_setup_key_file
fresh_server
run_setup_cmd
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
[[ ! -e "$CASE_DIR/info/agent-key.env" ]] && pass || fail "saved an agent key file without a key"
grep -qF 'ACCESS_TOKEN="acc-1"' "$CASE_DIR/info/headless-tokens.env" 2>/dev/null && pass || fail "session not saved"
out_has "Project created" && pass || fail "setup stopped: $(cat "$CASE_DIR/out")"

# --- An install made before the setup key: no header, as before ---
new_case signup_without_setup_key
fresh_server
run_setup_cmd
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
[[ -n "$(signup_args)" ]] && pass || fail "no sign-up call"
grep -qF "PayRam-Setup-Key" "$CASE_DIR/stdin" && fail "sent a setup key it does not have" || pass

# --- Refused for want of the setup key: says how to get it, keeps the key, saves nothing ---
new_case signup_setup_key_refused
with_setup_key_file
reply root-exist 200 '{"exist":false,"setupKeyRequired":true}'
reply signup 401 '{"error":{"code":"SETUP_KEY_REQUIRED","message":"This PayRam was installed with a setup key"}}'
run_setup_cmd
[[ "$RC" -ne 0 ]] && pass || fail "exit 0, want an error"
out_has "--show-setup-key" && pass || fail "does not say how to get the link: $(cat "$CASE_DIR/out")"
[[ -e "$CASE_DIR/info/setup-key" ]] && pass || fail "deleted the setup key although sign-up failed"
[[ ! -e "$CASE_DIR/info/headless-tokens.env" ]] && pass || fail "saved tokens after a refused sign-up"
grep -qF '/api/v1/member/agent-keys' "$CASE_DIR/args" && fail "asked for an agent key without an account" || pass

# --- The account already exists: the leftover setup key is deleted ---
new_case setup_after_sign_up
with_setup_key_file
reply root-exist 200 '{"exist":true,"setupKeyRequired":false}'
run_setup_cmd
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0"
[[ ! -e "$CASE_DIR/info/setup-key" ]] && pass || fail "setup key kept after the account exists"
[[ -z "$(signup_args)" ]] && pass || fail "signed up again"

# --- PAYRAM_SETUP_KEY may be the whole sign-up link ---
new_case signup_with_link
fresh_server
PAYRAM_SETUP_KEY="https://pay.example.com/signup#setup=$SETUP_KEY" run_setup_cmd
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
grep -qxF "header = \"PayRam-Setup-Key: $SETUP_KEY\"" "$CASE_DIR/stdin" && pass || fail "the key was not taken from the link"

# --- The password is never on a command line, and reaches PayRam as typed ---
new_case password_not_in_process_list
fresh_server
reply signin 200 '{"accessToken":"acc-1","refreshToken":"ref-1"}'
run_setup_cmd
grep -qF 'Correct-horse-1' "$CASE_DIR/args" && fail "sign-up: the password is on a command line" || pass
grep -qF 'owner@example.com' "$CASE_DIR/args" && fail "sign-up: the email is on a command line" || pass
grep -qxF 'data = "{\"email\":\"owner@example.com\",\"password\":\"Correct-horse-1\"}"' "$CASE_DIR/stdin" && pass || fail "sign-up body: $(cat "$CASE_DIR/stdin")"
rm -f "$CASE_DIR/stdin" "$CASE_DIR/args"
run_signin
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC, want 0: $(cat "$CASE_DIR/out")"
grep -qF 'correct horse' "$CASE_DIR/args" && fail "sign-in: the password is on a command line" || pass
grep -qxF 'data = "{\"email\":\"merchant@example.com\",\"password\":\"correct horse\"}"' "$CASE_DIR/stdin" && pass || fail "sign-in body: $(cat "$CASE_DIR/stdin")"
# curl reads \\ and \" in its config as one character each; nothing else changes.
[[ "$("$BASH_BIN" -c 'source "$1"; curl_config data "$2"' _ "$LIB" 'a\b"c $d `e` %s é')" == 'data = "a\\b\"c $d `e` %s é"' ]] && pass || fail "a special character is not kept"

# run_main "CODE" ARGS: main itself, with HOME=$CASE_DIR/home, after CODE.
run_main() {
  RC=0
  mkdir -p "$CASE_DIR/home"
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" HOME="$CASE_DIR/home" "$BASH_BIN" -c '
    source "$1"
    ensure_assets() { :; }
    ORIG_DIR="$CASE_DIR"
    PAYRAM_EMAIL="owner@example.com"
    PAYRAM_PASSWORD="Correct-horse-1"
    troubleshoot() { echo "troubleshoot $*"; }
    ensure_setup_mode() { return 0; }
    eval "$2"
    main $3
  ' run_main "$LIB" "$1" "$2" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}
# installed_in DIR: what setup_payram.sh leaves there for a new install.
installed_in() {
  mkdir -p "$1/.payraminfo"
  printf 'RETAINED_PORTS="8090:80"\nPAYRAM_HOME="%s"\nNETWORK_TYPE="testnet"\n' "$1" > "$1/.payraminfo/config.env"
  printf '%s\n' "$SETUP_KEY" > "$1/.payraminfo/setup-key"
}

# --- The saved setup key goes only to the PayRam on this server ---
n=0
while IFS='|' read -r url goes; do
  n=$((n + 1))
  new_case "saved_key_$n"
  fresh_server
  installed_in "$CASE_DIR/home"
  PAYRAM_API_URL="$url" run_main "" setup
  [[ "$RC" -eq 0 ]] && pass || fail "$url: exit $RC: $(tail -3 "$CASE_DIR/out")"
  if grep -qF "$SETUP_KEY" "$CASE_DIR/stdin" "$CASE_DIR/args"; then sent=yes; else sent=no; fi
  [[ "$sent" == "$goes" ]] && pass || fail "$url: saved key sent: $sent, want $goes"
  # Another PayRam's first account does not use up the key of this one.
  if [[ -e "$CASE_DIR/home/.payraminfo/setup-key" ]]; then kept=yes; else kept=no; fi
  [[ "$kept" != "$goes" ]] && pass || fail "$url: saved key kept: $kept"
done <<'ROWS'
|yes
http://localhost|yes
http://localhost:8080|yes
https://127.0.0.1:8443/|yes
https://pay.example.com|no
http://10.0.0.5:8080|no
http://localhost.example.com|no
http://127.0.0.1.example.com|no
http://localhost:80@pay.example.com|no
ROWS

# --- With sudo, HOME is root's but the installer keeps its files in the home of
# the person who ran sudo ---
mkdir -p "$WORK_DIR/root-bin"
printf '#!/bin/bash\n[[ "$*" == "-u" ]] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$WORK_DIR/root-bin/id"
chmod +x "$WORK_DIR/root-bin/id"
new_case sudo_user_home
home_of() { env SUDO_USER="$1" PATH="$2$PATH" "$BASH_BIN" -c 'source "$1"; sudo_user_home' _ "$LIB" 2>&1; }
me="$(id -un)"
[[ "$(home_of "$me" "$WORK_DIR/root-bin:")" == "$(eval echo "~$me")" ]] && pass || fail "root, by sudo: $(home_of "$me" "$WORK_DIR/root-bin:")"
[[ -z "$(home_of "" "$WORK_DIR/root-bin:")" ]] && pass || fail "root itself has no sudo user"
[[ -z "$(home_of "$me" "")" ]] && pass || fail "took another person's home without being root"
BY_SUDO='sudo_user_home() { echo "$CASE_DIR/person"; };'

new_case sudo_finds_the_install
fresh_server
installed_in "$CASE_DIR/person"
run_main "$BY_SUDO" setup
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC: $(tail -3 "$CASE_DIR/out")"
grep -qF "PayRam-Setup-Key: $SETUP_KEY" "$CASE_DIR/stdin" && pass || fail "sign-up without the saved setup key"
grep -qF 'http://localhost:8090/api/v1/signup' "$CASE_DIR/calls" && pass || fail "not the installed port: $(tail -1 "$CASE_DIR/calls")"
[[ -e "$CASE_DIR/person/.payraminfo/headless-tokens.env" ]] && pass || fail "the session is not next to the install"

# An earlier run with sudo kept its session and wallet in root's home: still used.
new_case sudo_keeps_earlier_state
installed_in "$CASE_DIR/person"
rm "$CASE_DIR/person/.payraminfo/setup-key"
mkdir -p "$CASE_DIR/home/.payraminfo"
echo 'ACCESS_TOKEN="acc-old"' > "$CASE_DIR/home/.payraminfo/headless-tokens.env"
run_main "$BY_SUDO headless_main() { echo \"STATE \$PAYRAM_INFO_DIR\"; };" status
out_has "STATE $CASE_DIR/home/.payraminfo" && pass || fail "left the earlier session and wallet behind: $(cat "$CASE_DIR/out")"

# The whole one-step run: the install happens in the middle of it. It asks its
# questions on a terminal, which script(1) stands in for.
run_flow_on_a_terminal() {
  mkdir -p "$CASE_DIR/home"
  cat > "$CASE_DIR/flow.sh" <<EOF
export PATH="$FAKE_BIN:\$PATH" CASE_DIR="$CASE_DIR" HOME="$CASE_DIR/home"
source "$LIB"
ensure_assets() { :; }
ORIG_DIR="$CASE_DIR"
$1
is_payram_running() { return 1; }
wait_for_api() { :; }
run_as_root() {
  mkdir -p "$2/.payraminfo"
  cp "$CASE_DIR/new-install/.payraminfo/"* "$2/.payraminfo/"
}
cmd_setup() { echo "KEY FILE \$SETUP_KEY_FILE"; echo "STATE \$PAYRAM_INFO_DIR \$PAYRAM_CORE_DIR \$TOKEN_FILE \$CREDENTIALS_FILE \$API_KEY_FILE"; echo "API \$PAYRAM_API_URL"; exit 0; }
main --mainnet
EOF
  if script --version >/dev/null 2>&1; then
    script -qec "$BASH_BIN $CASE_DIR/flow.sh" /dev/null > "$CASE_DIR/out" 2>&1 < /dev/null
  else
    script -q /dev/null "$BASH_BIN" "$CASE_DIR/flow.sh" > "$CASE_DIR/out" 2>&1 < /dev/null
  fi
}
if ! command -v script >/dev/null 2>&1; then
  echo "SKIP [flow_*]: script(1) is not installed"
else
  new_case flow_with_sudo
  person="$CASE_DIR/person"
  installed_in "$person"; mv "$person" "$CASE_DIR/new-install"
  run_flow_on_a_terminal "$BY_SUDO" "$person"
  out_has "KEY FILE $person/.payraminfo/setup-key" && pass || fail "looks for the setup key elsewhere: $(tail -4 "$CASE_DIR/out")"
  out_has "STATE $person/.payraminfo $person/.payram-core $person/.payraminfo/headless-tokens.env $person/.payraminfo/root-credentials.env $person/.payraminfo/merchant-api-key.env" && pass || fail "state is kept elsewhere: $(tail -4 "$CASE_DIR/out")"
  out_has "API http://localhost:8090" && pass || fail "not the installed port"

  new_case flow_without_sudo
  person="$CASE_DIR/home"
  installed_in "$person"; mv "$person" "$CASE_DIR/new-install"
  run_flow_on_a_terminal "" "$person"
  out_has "KEY FILE $person/.payraminfo/setup-key" && pass || fail "looks for the setup key elsewhere: $(tail -4 "$CASE_DIR/out")"

  # The caller's own folder and address stay the caller's after the install.
  new_case flow_with_own_folder
  person="$CASE_DIR/person"
  installed_in "$person"; mv "$person" "$CASE_DIR/new-install"
  PAYRAM_INFO_DIR="$CASE_DIR/own" PAYRAM_API_URL="https://pay.example.com" run_flow_on_a_terminal "$BY_SUDO" "$person"
  out_has "STATE $CASE_DIR/own $person/.payram-core" && out_has "API https://pay.example.com" && pass || fail "the caller's settings were dropped: $(tail -4 "$CASE_DIR/out")"
  out_has "KEY FILE $CASE_DIR" && fail "uses the saved key for another PayRam" || pass
fi

echo "signin tests: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
