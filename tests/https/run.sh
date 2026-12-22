#!/usr/bin/env bash
# The Let's Encrypt certificate on a real server: systemd, Docker, PayRam, cron and
# certbot, against Pebble (Let's Encrypt's own test server), which really connects to
# port 80 of the domain for every certificate. Takes about 5 minutes and 10 GB.
#
#   tests/https/run.sh        PAYRAM_VERSION=3.14.0 tests/https/run.sh
#   KEEP=1 tests/https/run.sh   leaves the server and the logs to look at
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
VERSION="${PAYRAM_VERSION:-3.14.0}"
case "$(uname -m)" in arm64|aarch64) TAG="$VERSION-arm64" ;; *) TAG="$VERSION" ;; esac
M=payram-test-https NET=payram-test-https PEBBLE=payram-test-pebble
A=shop.test B=pay.test        # both lead to the server; nowhere.test does not
failed=0
WORK="$(mktemp -d)"
cleanup() { if [ -n "${KEEP:-}" ]; then echo "kept: $M, $PEBBLE, $WORK"; return; fi; docker rm -fv "$M" "$PEBBLE" >/dev/null 2>&1; docker network rm "$NET" >/dev/null 2>&1; rm -rf "${WORK:?}"; }
trap cleanup EXIT

on() { docker exec -e TERM=xterm "$M" bash -c "$1"; }
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   $what"; else echo "FAIL $what"; failed=1; fi; }
healthy() { for _ in $(seq 90); do on 'curl -kfsS -m 5 https://127.0.0.1/api/v1/health' 2>/dev/null | grep -q '"status":"ok"' && return 0; sleep 1; done; return 1; }
running() { [ "$(on "docker inspect -f '{{.State.Running}}' payram")" = "$1" ]; }
served() { healthy; on 'echo | openssl s_client -connect 127.0.0.1:443 2>/dev/null | openssl x509 -noout -serial'; }
serves_new() { local now; now="$(served)"; [ -n "$now" ] && [ -n "$1" ] && [ "$1" != "$now" ]; }
serves_same() { [ -n "$1" ] && [ "$1" = "$(served)" ]; }
renew() { on "payram-certificate renew $1" >/dev/null 2>&1; }
menu() { on "cd /root; printf '$1' | bash setup.sh" > "$WORK/menu.log" 2>&1; }
job_is_for() { on "grep -q 'renew $1\$' /etc/cron.d/payram-certbot-renewal"; }
# ends_in DOMAIN DAYS: the same certificate, but that close to its end (negative: past it).
ends_in() {
  on "cd /etc/letsencrypt/archive/$1; n=\$(ls cert*.pem | tr -dc '0-9\n' | sort -n | tail -1)
    openssl req -new -newkey rsa:2048 -nodes -keyout privkey\$n.pem -subj /CN=$1 -addext subjectAltName=DNS:$1 -out /tmp/r
    openssl x509 -req -in /tmp/r -signkey privkey\$n.pem -copy_extensions copy -not_before \$(date -u -d '-90 days' +%Y%m%d%H%M%SZ) -not_after \$(date -u -d '$2 days' +%Y%m%d%H%M%SZ) -out cert\$n.pem
    cp cert\$n.pem fullchain\$n.pem; docker restart -t 60 payram" >/dev/null 2>&1
}

docker build -q -t payram-test/droplet "$HERE/../droplet" >/dev/null && docker build -q -t "$M" "$HERE" >/dev/null || exit 1
docker image inspect "payramapp/payram:$TAG" >/dev/null 2>&1 || docker pull -q "payramapp/payram:$TAG" >/dev/null || exit 1
docker network create "$NET" >/dev/null
docker run -d --name "$PEBBLE" --network "$NET" --network-alias pebble -e PEBBLE_VA_SLEEPTIME=3 -e PEBBLE_WFE_NONCEREJECT=0 -e PEBBLE_AUTHZREUSE=0 \
  -v "$HERE/pebble.json:/pebble.json:ro" ghcr.io/letsencrypt/pebble:latest -config /pebble.json >/dev/null
docker run -d --name "$M" --network "$NET" --network-alias "$A" --network-alias "$B" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec "$M" >/dev/null
for _ in $(seq 60); do on 'docker info' >/dev/null 2>&1 && break; sleep 1; done
docker save "payramapp/payram:$TAG" | docker exec -i "$M" docker load >/dev/null
docker cp -q "$HERE/../../setup_payram.sh" "$M:/root/setup.sh"
# certbot is here already: the installer's own way, snap, does not run in a container.
on "sed -i 's/^install_certbot() {/install_certbot() { return 0; }\ninstall_certbot_with_snap() {/' /root/setup.sh"

echo "--- a new install"
on "cd /root; printf '2\n1\n$A\nshop@$A\ny\n\n\n\n\n' | bash setup.sh --mainnet --tag=$TAG" > "$WORK/install.log" 2>&1
check "HTTPS works" healthy
check "the renewal was tested with PayRam running, and passed" grep -q "$A renews by itself" "$WORK/install.log"

echo "--- an install from before 3.15"
OLD_JOB='1 1 * * * root certbot renew --quiet --deploy-hook "docker restart payram 2>/dev/null || true"'
make_old() { on "rm -f /usr/local/sbin/payram-certificate; sed -i '/_hook/d' /etc/letsencrypt/renewal/$A.conf; sed -i '/^SSL_MODE=/d' /root/.payraminfo/config.env; echo '$OLD_JOB' > /etc/cron.d/payram-certbot-renewal"; }
make_old; ends_in "$A" -3; before="$(served)"
on 'certbot renew --quiet --no-random-sleep-on-renew --deploy-hook "docker restart payram"' >/dev/null 2>&1
check "its own job cannot renew (the bug)" serves_same "$before"
on "cd /root; bash setup.sh --update --tag=$TAG --yes </dev/null" > "$WORK/update.log" 2>&1
check "--update renews the ended certificate" serves_new "$before"
check "and says so" grep -q "is renewed, and renews by itself" "$WORK/update.log"
check "and replaces the job" job_is_for "$A"

echo "--- by itself"
ends_in "$A" 5; before="$(served)"
on "sed -i -E 's/^[0-9]+ [0-9]+ (\* \* \* root )/* * \1/' /etc/cron.d/payram-certbot-renewal; systemctl restart cron"
for _ in $(seq 45); do serves_new "$before" && break; sleep 2; done
on "sed -i -E 's/^\* \* (\* \* \* root )/1 1 \1/' /etc/cron.d/payram-certbot-renewal; systemctl restart cron"
check "cron renews it" serves_new "$before"
started="$(on "docker inspect -f '{{.State.StartedAt}}' payram")"; renew "$A"
check "PayRam is left alone when nothing is due" test "$started" = "$(on "docker inspect -f '{{.State.StartedAt}}' payram")"

echo "--- when things go wrong"
ends_in "$A" 5; healthy; docker network disconnect "$NET" "$PEBBLE"
check "a failed renewal is reported" bash -c "! docker exec $M payram-certificate renew $A"
check "and PayRam runs" healthy
on 'payram-certificate stop'; docker restart "$M" >/dev/null; for _ in $(seq 60); do on 'docker info' >/dev/null 2>&1 && break; sleep 1; done
check "PayRam comes back after a power loss in the middle" healthy
on 'payram-certificate stop'; renew "$A"
check "and with the next daily run, even if it cannot renew" healthy
docker network connect --alias pebble "$NET" "$PEBBLE"
on 'docker stop -t 60 payram' >/dev/null; renew "$A"
check "PayRam stopped by an update stays stopped" running false
on 'docker start payram' >/dev/null

echo "--- a renewal and an update at the same time"
ends_in "$A" 5; before="$(served)"
on "(payram-certificate renew $A >/dev/null 2>&1 &); for i in \$(seq 100); do [ -e /var/lib/payram-certificate.stopped ] && break; sleep 0.1; done; cd /root; docker tag payramapp/payram:$TAG payramapp/payram:0.0.1; sed -i 's/^validate_docker_tag() {/validate_docker_tag() { return 0; }\nvalidate_docker_tag_hub() {/; s/^pull_payram_image() {/pull_payram_image() { return 0; }\npull_payram_image_hub() {/' setup.sh; bash setup.sh --update --tag=0.0.1 --unattended </dev/null" > "$WORK/both.log" 2>&1
check "the update waited for the renewal" grep -q "Waiting until that is done" "$WORK/both.log"
check "and succeeded" grep -q "container updated successfully" "$WORK/both.log"
check "with the new certificate" serves_new "$before"
check "its copy of the database is of a stopped PayRam" on '[ ! -e "$(ls -d /root/.payram-backups/*/ | tail -1)data/db/postgres/postmaster.pid" ]'

echo "--- a renewal and the updater at the same time"
LOCK=/var/lib/payram-updater/container.lock
ends_in "$A" 5; before="$(served)"
on "(flock 9; sleep 20) 9>>$LOCK & sleep 1; (payram-certificate renew $A >/dev/null 2>&1; echo \$? > /tmp/renewed) & sleep 12; docker inspect -f '{{.State.Running}}' payram > /tmp/during; wait"
check "while the updater works, the renewal leaves PayRam running" on 'grep -q true /tmp/during'
check "and renews when the updater is done" serves_new "$before"
check "the lock is free again" on "sleep 2; flock -n $LOCK true"
ends_in "$A" 5; healthy
on "(payram-certificate renew $A >/dev/null 2>&1 &); for i in \$(seq 100); do [ -e /var/lib/payram-certificate.stopped ] && break; sleep 0.1; done; curl -s -m 20 -X POST http://127.0.0.1:2567/upgrade/run -H 'Content-Type: application/json' -d '{\"requestedTarget\":\"3.14.0\"}'; sleep 2; curl -s http://127.0.0.1:2567/upgrade/status" > "$WORK/refused.log" 2>&1
check "an update that starts during a renewal is refused, with nothing changed" grep -q 'CONCURRENCY_BLOCKED.*Nothing was changed' "$WORK/refused.log"
check "and PayRam runs" healthy

echo "--- changes"
before="$(served)"; menu '5\n1\nnowhere.test\ny\na@b.test\n'
check "a domain that does not lead here: nothing changes" serves_same "$before"
check "its job neither" job_is_for "$A"
menu "5\n1\n$B\ny\na@b.test\n"
check "another domain: the new certificate" serves_new "$before"
check "the old one is deleted only then" on "[ ! -e /etc/letsencrypt/live/$A ] && [ -e /etc/letsencrypt/live/$B ]"
check "and the job follows" job_is_for "$B"
on "openssl req -x509 -newkey rsa:2048 -nodes -days 20 -subj /CN=own -keyout /tmp/k -out /tmp/c; cp /tmp/c /etc/letsencrypt/live/$B/fullchain.pem; cp /tmp/k /etc/letsencrypt/live/$B/privkey.pem" >/dev/null 2>&1
own="$(on 'openssl x509 -in /tmp/c -noout -serial')"; menu '5\n2\n\n\ny\n'
check "the merchant's own certificate" serves_same "$own"
on 'certbot renew --force-renewal --no-random-sleep-on-renew; docker restart -t 60 payram' >/dev/null 2>&1
check "certbot does not put its own back" serves_same "$own"
menu '5\n1\n\n'
check "straight back to Let's Encrypt is refused" grep -q "Choose 'Remove SSL' first" "$WORK/menu.log"
check "and PayRam keeps the merchant's" serves_same "$own"
menu '5\n3\ny\n'; menu "5\n1\n$B\ny\na@b.test\n"
check "after removing HTTPS it works, with the merchant's kept aside" on "ls -d /etc/letsencrypt/live/$B.own-* && [ -L /etc/letsencrypt/live/$B/fullchain.pem ]"
check "and is served" serves_new "$own"
exit "$failed"
