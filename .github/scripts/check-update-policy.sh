#!/usr/bin/env bash
# Checks updater-configs/upgrade-policy.json before it reaches servers.
#
# usage: check-update-policy.sh POLICY [PREVIOUS_POLICY]
#
# PREVIOUS_POLICY is the one servers have now (main's). With
# REQUIRE_SIGNATURE=true the .sig next to POLICY must be valid too.
set -euo pipefail

policy="$1"
previous="${2:-}"
public_file="${PUBLIC_KEY_FILE:-updater-configs/upgrade-policy.pub}"
failed=0
problem() { echo "::error file=$policy::$1"; failed=1; }

if ! jq -e 'type == "object"' "$policy" >/dev/null 2>&1; then
  problem "It is not a JSON object."
  exit 1
fi

# What payram-updater needs to read (internal/policy/release_info.go). A
# release without a usable entry is never installed by itself, so a mistake is
# safe, but the merchant would see no notes: catch it here.
problems="$(jq -r '
  def text: type == "string" and (gsub("\\s"; "") | length) > 0;
  (.latest // "") as $latest
  | (if (.releases | type) == "array" and (.releases | index($latest)) != null then empty
     else "latest (\($latest)) is not in releases." end),
    (if (.sequence | type) == "number" and .sequence > 0 and .sequence == (.sequence | floor) then empty
     else "sequence must be a whole number above 0; it goes up with every change." end),
    (if (.release_info | type) != "object" then "release_info is missing."
     elif (.release_info[$latest] | type) != "object" then "release_info has no entry for \($latest), the newest release."
     elif (.release_info | any(.[]; type != "object")) then "release_info has an entry that is not an object."
     else (.release_info | to_entries[] | .key as $v | .value
       | (if .auto_update == "allowed" or .auto_update == "manual" then empty
          else "release_info \($v): auto_update must be \"allowed\" or \"manual\"." end),
         (if .auto_update == "manual" and (.manual_reason | text | not) then "release_info \($v): a manual release needs a manual_reason, which the merchant reads." else empty end),
         (if (.summary | text) then empty else "release_info \($v): summary is empty; it is what the merchant reads before updating." end),
         (if .wait_hours == null or ((.wait_hours | type) == "number" and .wait_hours >= 1 and .wait_hours <= 720) then empty
          else "release_info \($v): wait_hours must be a number from 1 to 720." end),
         (if .notes_url == null or (.notes_url | type == "string" and test("^https://([a-z0-9-]+\\.)*payram\\.com(/|$)")) then empty
          else "release_info \($v): notes_url must be an https address on payram.com." end),
         (if .published_at == null or (.published_at | type == "string" and test("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$")) then empty
          else "release_info \($v): published_at must look like 2027-01-20T10:00:00Z." end))
     end)
' "$policy")" || problem "It could not be checked: a value has a type this check does not expect."
while IFS= read -r line; do
  [ -n "$line" ] && problem "$line"
done <<<"$problems"

if [ -n "$previous" ] && [ -s "$previous" ] && ! cmp -s "$policy" "$previous"; then
  now="$(jq -r '.sequence // 0 | tonumber? // 0' "$policy")"
  before="$(jq -r '.sequence // 0 | tonumber? // 0' "$previous")"
  if [ "$now" -le "$before" ]; then
    problem "The file changed but its sequence ($now) is not above the published one ($before); servers would refuse it."
  fi
fi

if [ "${REQUIRE_SIGNATURE:-false}" = "true" ]; then
  if [ ! -s "$public_file" ]; then
    # Until the policy key exists nothing installs by itself anywhere.
    echo "::warning::$public_file does not exist yet, so the signature is not checked and no server installs updates by itself."
  elif [ ! -s "$policy.sig" ]; then
    problem "It has no signature ($policy.sig). Approve the signing job of the \"Update policy\" workflow on develop."
  else
    work="$(mktemp -d)"
    trap 'rm -f "$work/message" "$work/signature" "$work/public.der"; rmdir "$work"' EXIT
    { printf 'payram-update-policy v1\n'; cat "$policy"; } > "$work/message"
    # An Ed25519 public key in DER is this fixed prefix and the 32 bytes.
    { printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; tr -d '[:space:]' < "$public_file" | openssl base64 -d -A; } > "$work/public.der"
    tr -d '[:space:]' < "$policy.sig" | openssl base64 -d -A > "$work/signature"
    if ! openssl pkeyutl -verify -pubin -keyform DER -inkey "$work/public.der" -rawin -in "$work/message" -sigfile "$work/signature" >/dev/null 2>&1; then
      problem "The signature is not for this file. It changed after it was signed: approve the signing job again."
    fi
  fi
fi

[ "$failed" = 0 ] && echo "The update policy is good."
exit "$failed"
