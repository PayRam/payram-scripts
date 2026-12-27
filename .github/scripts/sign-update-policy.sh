#!/usr/bin/env bash
# Signs updater-configs/upgrade-policy.json into upgrade-policy.json.sig.
# Servers install a release by themselves only from a signed policy; the
# dashboard's Update button works without it.
#
# Needs UPDATE_POLICY_SIGNING_KEY (Ed25519 private key, PEM). Its public half
# must be the one in updater-configs/upgrade-policy.pub, which is also built
# into payram-updater (internal/policy/signature.go, SigningPublicKey).
set -euo pipefail

policy="${1:-updater-configs/upgrade-policy.json}"
public_file="${2:-updater-configs/upgrade-policy.pub}"

if [ -z "${UPDATE_POLICY_SIGNING_KEY:-}" ]; then
  echo "ERROR: UPDATE_POLICY_SIGNING_KEY is empty" >&2
  exit 1
fi

umask 077
work="$(mktemp -d)"
trap 'rm -f "$work/key.pem" "$work/public.pem" "$work/message" "$work/signature"; rmdir "$work"' EXIT

printf '%s\n' "$UPDATE_POLICY_SIGNING_KEY" > "$work/key.pem"
openssl pkey -in "$work/key.pem" -pubout -out "$work/public.pem"
public="$(openssl pkey -pubin -in "$work/public.pem" -outform DER | tail -c 32 | openssl base64 -A)"
if [ "$public" != "$(tr -d '[:space:]' < "$public_file")" ]; then
  echo "ERROR: the signing key's public half is not the one in $public_file" >&2
  exit 1
fi

# The same bytes as SignedMessage in payram-updater's internal/policy.
{ printf 'payram-update-policy v1\n'; cat "$policy"; } > "$work/message"
openssl pkeyutl -sign -inkey "$work/key.pem" -rawin -in "$work/message" -out "$work/signature"
{ openssl base64 -A -in "$work/signature"; echo; } > "$policy.sig"
echo "Signed $policy"
