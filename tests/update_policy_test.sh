#!/usr/bin/env bash
# Tests .github/scripts/{sign,check}-update-policy.sh with throwaway keys.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
count=0

policy() { # FILTER -> writes $work/policy.json
  jq "$1" > "$work/policy.json" <<'JSON'
{"schema_version":1,"latest":"3.15.0","releases":["3.15.0","3.14.0"],"sequence":2,
 "release_info":{"3.15.0":{"published_at":"2027-01-20T10:00:00Z","auto_update":"allowed","summary":"New things.","notes_url":"https://docs.payram.com/x"}}}
JSON
  rm -f "$work/policy.json.sig"
}
check() { PUBLIC_KEY_FILE="$work/key.pub" .github/scripts/check-update-policy.sh "$work/policy.json" "$@" 2>&1; }
expect() { # good|bad NAME [TEXT] [args...]
  local want="$1" name="$2" text="${3:-}"; shift; shift; [ $# -gt 0 ] && shift
  local out code=0
  out="$(check "$@")" || code=$?
  count=$((count + 1))
  if { [ "$want" = good ] && [ "$code" != 0 ]; } || { [ "$want" = bad ] && [ "$code" = 0 ]; } || [[ "$out" != *"$text"* ]]; then
    echo "FAIL $name (exit $code): $out"; failures=$((failures + 1))
  fi
}
sign() { UPDATE_POLICY_SIGNING_KEY="$(cat "$1")" .github/scripts/sign-update-policy.sh "$work/policy.json" "$work/key.pub" >/dev/null 2>&1; }

for name in key other; do openssl genpkey -algorithm ed25519 -out "$work/$name.pem" 2>/dev/null; done
openssl pkey -in "$work/key.pem" -pubout -outform DER | tail -c 32 | openssl base64 -A > "$work/key.pub"

policy .;                                                    expect good "a complete policy"
policy '.release_info["3.15.0"].auto_update="manual"';       expect bad  "manual without a reason" "manual_reason"
policy '.release_info["3.15.0"] += {auto_update:"manual",manual_reason:"Payouts."}'; expect good "manual with a reason"
policy '.release_info["3.15.0"].auto_update="yes"';          expect bad  "an unknown mark" "auto_update"
policy 'del(.release_info["3.15.0"].auto_update)';           expect bad  "no mark" "auto_update"
policy '.release_info["3.15.0"].summary=" \n"';              expect bad  "an empty summary" "summary"
policy '.release_info["3.15.0"].wait_hours=0';               expect bad  "no wait at all" "wait_hours"
policy '.release_info["3.15.0"].wait_hours=4';               expect good "a short wait"
policy '.release_info["3.15.0"].notes_url="https://payram.com.evil.io/"'; expect bad "a foreign link" "notes_url"
policy '.release_info["3.15.0"].published_at="yesterday"';   expect bad  "an unreadable date" "published_at"
policy 'del(.release_info["3.15.0"])';                       expect bad  "no entry for the newest release" "no entry for 3.15.0"
policy '.release_info["3.14.0"]="manual"';                  expect bad  "an older entry that is text" "not an object"
policy '.releases="3.15.0"';                                 expect bad  "releases that is text" "not in releases"
policy '.release_info["3.15.0"].notes_url=["x"]';            expect bad  "a link that is a list" "notes_url"
policy 'del(.release_info)';                                 expect bad  "no release_info" "release_info is missing"
policy '.latest="3.16.0"';                                   expect bad  "latest is not published" "not in releases"
policy '.sequence="2"';                                      expect bad  "a sequence that is text" "sequence"
policy 'del(.sequence)';                                     expect bad  "no sequence" "sequence"
echo '{broken' > "$work/policy.json";                        expect bad  "not JSON" "not a JSON object"

policy '.sequence=2'; cp "$work/policy.json" "$work/published.json"
expect good "unchanged since it was published" "" "$work/published.json"
policy '.schema_version=2';                                  expect bad  "changed with the same sequence" "not above" "$work/published.json"
policy '.sequence=3';                                        expect good "changed with a higher sequence" "" "$work/published.json"
# A release pulled back: gone from the lists, latest back, sequence up.
policy '.sequence=3 | .releases=["3.15.1"]+.releases | .latest="3.15.1" | .release_info["3.15.1"]=.release_info["3.15.0"]'; cp "$work/policy.json" "$work/published.json"
policy '.sequence=4';                                        expect good "a release pulled back" "" "$work/published.json"
echo '{"latest":"3.14.0"}' > "$work/published.json"
policy .;                                                    expect good "the published file has no sequence yet" "" "$work/published.json"

export REQUIRE_SIGNATURE=true
policy .;                                                    expect bad  "not signed" "no signature"
sign "$work/key.pem";                                        expect good "signed"
jq '.latest="3.14.0"' "$work/policy.json" > "$work/p" && mv "$work/p" "$work/policy.json"
expect bad "changed after signing" "not for this file"
count=$((count + 1)); policy .
if sign "$work/other.pem" || [ -e "$work/policy.json.sig" ]; then echo "FAIL another key signed it"; failures=$((failures + 1)); fi
mv "$work/key.pub" "$work/key.gone";                         expect good "no public key yet: a warning, nothing blocked" "does not exist yet"

echo "$((count - failures)) of $count policy checks pass"
[ "$failures" = 0 ]
