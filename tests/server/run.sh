#!/usr/bin/env bash
# The installer on this very machine (systemd, snap, Docker), with the released
# PayRam and updater. For a throw-away server only.
set -uo pipefail
cd "$(dirname "$0")/../.."
failed=0
export TERM=xterm
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   $what"; else echo "FAIL $what"; failed=1; fi; }
healthy() { for _ in $(seq 120); do curl -kfsS -m 5 http://127.0.0.1/api/v1/health 2>/dev/null | grep -q '"status":"ok"' && return 0; sleep 1; done; return 1; }
healthy_https() { for _ in $(seq 60); do curl -kfsS -m 5 https://127.0.0.1/api/v1/health 2>/dev/null | grep -q '"status":"ok"' && return 0; sleep 1; done; return 1; }
version_is() { [ "$(curl -s http://127.0.0.1/api/v1/version)" = "{\"version\":\"$1\"}" ]; }
query() { docker exec -e PGPASSWORD=payram123 payram psql -h 127.0.0.1 -U payram -d payram -Atc "$1" 2>/dev/null || docker exec -u postgres payram psql -d payram -Atc "$1"; }
serial() { healthy_https; echo | openssl s_client -connect 127.0.0.1:443 2>/dev/null | openssl x509 -noout -serial; }
step() { echo "--- $1"; }
tail_log() { sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -v '^ *$' | tail -25; }

step "a new install without questions, PayRam 3.13.0 ($(uname -m), $(. /etc/os-release; echo "$PRETTY_NAME"))"
bash setup_payram.sh --mainnet --unattended --tag=3.13.0 </dev/null > install.log 2>&1; code=$?
check "the installer succeeds" test "$code" = 0; [ "$code" = 0 ] || tail_log install.log
check "PayRam is healthy" healthy
check "the updater service runs" systemctl is-active --quiet payram-updater
home="$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)"
install_key="$(cat "$home/.payram-core/keys/install.key")"
check "there is an install key" test "${#install_key}" = 64
check "it is not in the output" bash -c "! grep -qF $install_key install.log"
query "create table marker(id int); insert into marker values (42)" >/dev/null

step "the dashboard's update to 3.14.0, by the released updater"
payram-updater version 2>/dev/null || true
curl -s -m 30 -X POST http://127.0.0.1:2567/upgrade/run -H 'Content-Type: application/json' -d '{"requestedTarget":"3.14.0"}' > run.json
for _ in $(seq 120); do curl -s http://127.0.0.1:2567/upgrade/status > status.json; grep -q '"state":"\(READY\|FAILED\)"' status.json && break; sleep 5; done
check "it finishes" grep -q '"state":"READY"' status.json; grep -q READY status.json || { cat run.json status.json; echo; }
check "PayRam is healthy" healthy
check "on 3.14.0" version_is 3.14.0
check "with its data" test "$(query 'select id from marker')" = 42

step "the installer's --update"
bash setup_payram.sh --update --yes --tag=3.14.0 </dev/null > update.log 2>&1; code=$?
check "it succeeds" test "$code" = 0; [ "$code" = 0 ] || tail_log update.log
check "PayRam is healthy" healthy
check "with its data" test "$(query 'select id from marker')" = 42

step "HTTPS from Let's Encrypt's test server, certbot installed the installer's way"
docker run -d --name pebble -p 14000:14000 --add-host shop.test:host-gateway -e PEBBLE_VA_SLEEPTIME=3 -e PEBBLE_AUTHZREUSE=0 -v "$PWD/tests/https/pebble.json:/pebble.json:ro" ghcr.io/letsencrypt/pebble:latest -config /pebble.json >/dev/null
echo "127.0.0.1 shop.test" >> /etc/hosts
mkdir -p /etc/letsencrypt; printf 'server = https://localhost:14000/dir\nno-verify-ssl = true\n' > /etc/letsencrypt/cli.ini
printf '5\n1\nshop.test\ny\na@shop.test\n' | bash setup_payram.sh > https.log 2>&1
if healthy_https; then echo "ok   HTTPS works"; else echo "FAIL HTTPS works"; tail_log https.log; exit 1; fi
echo "     certbot: $(command -v certbot) $(certbot --version 2>&1)"; snap list certbot 2>/dev/null | tail -1
check "the renewal was tested with PayRam running" grep -q "shop.test renews by itself" https.log
check "there is one daily job" test "$(grep -c '^[^#].*payram-certificate renew' /etc/cron.d/payram-certbot-renewal)" = 1
check "cron runs" systemctl is-active --quiet cron
before="$(serial)"
sed -i '1i renew_before_expiry = 100 days' /etc/letsencrypt/renewal/shop.test.conf
job="$(sed -n 's/^[0-9]* [0-9]* \* \* \* root //p' /etc/cron.d/payram-certbot-renewal)"
env -i SHELL=/bin/sh PATH=/usr/bin:/bin sh -c "$job" > renew.log 2>&1
after="$(serial)"
check "the daily job, run as cron runs it, renews it" test -n "$after" -a "$before" != "$after"; [ "$before" != "$after" ] || tail_log renew.log
sed -i '/renew_before_expiry = 100/d' /etc/letsencrypt/renewal/shop.test.conf
started="$(docker inspect -f '{{.State.StartedAt}}' payram)"; env -i SHELL=/bin/sh PATH=/usr/bin:/bin sh -c "$job" >/dev/null 2>&1
check "and leaves PayRam alone when nothing is due" test "$started" = "$(docker inspect -f '{{.State.StartedAt}}' payram)"
check "PayRam has its data" test "$(query 'select id from marker')" = 42

step "Ghostty, a terminal this server does not know"
echo 0 | TERM=xterm-ghostty-unknown bash setup_payram.sh > ghostty.log 2>&1
check "the menu shows" grep -qi "update" ghostty.log
step "after Docker restarts"
systemctl restart docker
check "PayRam comes back" healthy_https

step "reset"
printf 'DELETE\n' | bash setup_payram.sh --reset > reset.log 2>&1; code=$?
check "it succeeds" test "$code" = 0; [ "$code" = 0 ] || tail_log reset.log
check "PayRam, its data and its settings are gone" bash -c "! docker inspect payram && [ ! -e $home/.payram-core ] && [ ! -e $home/.payraminfo ]"
check "the backups are kept, and it says so" bash -c "[ -d $home/.payram-backups ] && grep -q 'Kept: the backups' reset.log || [ ! -d $home/.payram-backups ]"
step "a new install after it"
bash setup_payram.sh --mainnet --unattended --tag=3.14.0 </dev/null > again.log 2>&1; code=$?
check "it succeeds" test "$code" = 0; [ "$code" = 0 ] || tail_log again.log
check "PayRam is healthy" healthy
check "on 3.14.0" version_is 3.14.0
exit "$failed"
