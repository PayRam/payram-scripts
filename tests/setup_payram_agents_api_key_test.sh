#!/usr/bin/env bash
# Tests setup_payram_agents.sh ensure_api_key against a fake PayRam. From v3.14
# every read of a project's API keys returns a masked value ("****abcd"), so a
# key read from the API must never be saved as PAYRAM_API_KEY: only the saved
# file is reused, and otherwise a new key is created. No network is touched:
# curl in this test answers from files. Run it as a regular user, on bash 3.2 and 5:
#
#   bash tests/setup_payram_agents_api_key_test.sh
#   BASH_BIN=/bin/bash bash tests/setup_payram_agents_api_key_test.sh
set -u

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
AGENTS_SCRIPT="${AGENTS_SCRIPT:-$REPO_DIR/setup_payram_agents.sh}"
BASH_BIN="${BASH_BIN:-bash}"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

if [[ "$(grep -v '^[[:space:]]*$' "$AGENTS_SCRIPT" | tail -1)" != 'main "$@"' ]]; then
  echo "$AGENTS_SCRIPT no longer ends with 'main \"\$@\"'; update this test."
  exit 1
fi
LIB="$WORK_DIR/setup_payram_agents_functions.sh"
sed '/^main "\$@"$/d' "$AGENTS_SCRIPT" > "$LIB"

# curl answers like `curl -s -w "\n%{http_code}"`: the body, a newline, the
# status. A reply is $CASE_DIR/reply-<name>: first line the status, the rest the
# body. Every call is recorded as "METHOD URL".
FAKE_BIN="$WORK_DIR/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'FAKE'
#!/usr/bin/env bash
url=""; method="GET"; prev=""
for arg in "$@"; do
  [[ "$arg" == http* ]] && url="$arg"
  [[ "$prev" == "-X" ]] && method="$arg"
  prev="$arg"
done
echo "$method $url" >> "$CASE_DIR/calls"
case "$method $url" in
  "GET "*/api/v1/external-platform/details) reply="$CASE_DIR/reply-projects" ;;
  "GET "*/api-key) reply="$CASE_DIR/reply-list-keys" ;;
  "POST "*/api-key) reply="$CASE_DIR/reply-create-key" ;;
  *) reply="" ;;
esac
if [[ -z "$reply" || ! -f "$reply" ]]; then printf '{}\n404'; exit 0; fi
printf '%s\n%s' "$(sed '1d' "$reply")" "$(head -1 "$reply")"
FAKE
chmod +x "$FAKE_BIN/curl"

PASSED=0
FAILED=0
CASE=""
CASE_DIR=""
RC=0
pass() { PASSED=$((PASSED + 1)); }
fail() { FAILED=$((FAILED + 1)); echo "FAIL [$CASE] $*"; }

new_case() {
  CASE="$1"
  CASE_DIR="$WORK_DIR/$CASE"
  mkdir -p "$CASE_DIR"
  : > "$CASE_DIR/calls"
  reply projects 200 '[{"id":7,"name":"Shop"}]'
  reply create-key 201 '{"key":"fullkey1234567890abcdef","status":"active"}'
}
reply() { printf '%s\n%s\n' "$2" "$3" > "$CASE_DIR/reply-$1"; }

run_ensure_api_key() {
  RC=0
  printf 'ACCESS_TOKEN="acc-1"\n' > "$CASE_DIR/tokens.env"
  PATH="$FAKE_BIN:$PATH" CASE_DIR="$CASE_DIR" "$BASH_BIN" -c '
    source "$1"
    PAYRAM_API_URL="http://payram.test"
    TOKEN_FILE="$2/tokens.env"
    PAYRAM_INFO_DIR="$2"
    API_KEY_FILE="$2/merchant-api-key.env"
    ensure_api_key
  ' run_ensure_api_key "$LIB" "$CASE_DIR" > "$CASE_DIR/out" 2>&1 < /dev/null || RC=$?
}

saved_key() { sed -n 's/^PAYRAM_API_KEY="\(.*\)"$/\1/p' "$CASE_DIR/merchant-api-key.env" 2>/dev/null; }
expect_saved_key() { [[ "$(saved_key)" == "$1" ]] && pass || fail "saved key '$(saved_key)', want '$1'"; }
expect_no_call() { grep -q -E -- "$1" "$CASE_DIR/calls" && fail "unexpected call: $(grep -E -- "$1" "$CASE_DIR/calls" | head -1)" || pass; }
expect_call() { grep -q -E -- "$1" "$CASE_DIR/calls" && pass || fail "no call matching: $1"; }

# --- The API only returns a masked key (v3.14): a new key is created, never the masked one saved ---
new_case masked_read_is_never_saved
reply list-keys 200 '[{"key":"****abcd","status":"active"}]'
run_ensure_api_key
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC: $(cat "$CASE_DIR/out")"
expect_saved_key "fullkey1234567890abcdef"
expect_call '^POST .*/api-key$'

# --- A saved key is reused: nothing is read from or created through the API ---
new_case saved_key_is_reused
printf 'PAYRAM_BASE_URL="http://payram.test"\nPAYRAM_API_KEY="savedkey0123456789"\n' > "$CASE_DIR/merchant-api-key.env"
reply list-keys 200 '[{"key":"****6789","status":"active"}]'
run_ensure_api_key
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC: $(cat "$CASE_DIR/out")"
expect_saved_key "savedkey0123456789"
expect_no_call '/api-key$'

# --- A file that already holds a masked value (written by an earlier version) is not reused ---
new_case saved_masked_key_is_replaced
printf 'PAYRAM_BASE_URL="http://payram.test"\nPAYRAM_API_KEY="****6789"\n' > "$CASE_DIR/merchant-api-key.env"
run_ensure_api_key
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC: $(cat "$CASE_DIR/out")"
expect_saved_key "fullkey1234567890abcdef"

# --- No saved file and no readable key: a new one is created and saved with mode 600 ---
new_case nothing_saved_creates_one
run_ensure_api_key
[[ "$RC" -eq 0 ]] && pass || fail "exit $RC: $(cat "$CASE_DIR/out")"
expect_saved_key "fullkey1234567890abcdef"
mode="$(stat -c %a "$CASE_DIR/merchant-api-key.env" 2>/dev/null || stat -f %Lp "$CASE_DIR/merchant-api-key.env")"
[[ "$mode" == "600" ]] && pass || fail "mode $mode, want 600"
grep -q 'fullkey1234567890abcdef' "$CASE_DIR/out" && fail "the full key was printed" || pass

# --- Creating fails: nothing masked is saved as a fallback ---
new_case create_fails
reply list-keys 200 '[{"key":"****abcd","status":"active"}]'
reply create-key 500 '{"error":"boom"}'
run_ensure_api_key
[[ "$RC" -ne 0 ]] && pass || fail "exit 0 after a failed create"
[[ ! -e "$CASE_DIR/merchant-api-key.env" ]] && pass || fail "a key file was written: $(cat "$CASE_DIR/merchant-api-key.env")"

echo "api key tests: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
