#!/usr/bin/env bash
# Runs --update on simulated DigitalOcean droplets from older snapshots, with real
# systemd, Docker and PayRam. Each case is a privileged container; they run at the
# same time and take about 5 minutes. Needs Docker, git, 15 GB of disk and a clone of
# payram-digitalocean:
#
#   DROPLET_REPO=/path/to/payram-digitalocean tests/droplet/run.sh [case ...]
#
# Cases: oldest newest undo unhealthy refused interrupted powerloss
#   OLD_VERSION (3.13.0) runs before the update, NEW_VERSION (3.14.0) after it.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SETUP="$HERE/../../setup_payram.sh"
DROPLET_REPO="${DROPLET_REPO:?set DROPLET_REPO to a clone of payram-digitalocean}"
OLD_VERSION="${OLD_VERSION:-3.13.0}"; NEW_VERSION="${NEW_VERSION:-3.14.0}"
OLDEST=v1.0.1   # snapshots that passed the key with -e
NEWEST=1ef626e  # the last commit that ran PayRam its own way
case "$(uname -m)" in arm64|aarch64) ARCH=-arm64 ;; *) ARCH="" ;; esac
IMAGE=payram-test/droplet
WORK="$(mktemp -d)"
machines=()
cleanup() { for m in ${machines[@]+"${machines[@]}"}; do docker rm -fv "$m" >/dev/null 2>&1; done; rm -rf "${WORK:?}"; }
trap cleanup EXIT

on() { docker exec "$M" bash -c "$1"; }
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   [$CASE] $what"; else echo "FAIL [$CASE] $what"; fi; }
healthy() { local i; for i in $(seq 90); do on 'curl -fsS -m 5 http://127.0.0.1/api/v1/health' 2>/dev/null | grep -q '"status":"ok"' && return 0; sleep 2; done; return 1; }
query() { on "docker exec -u postgres $1 psql -d payram -Atc \"$2\" 2>/dev/null || docker exec -e PGPASSWORD=payram123 $1 psql -h 127.0.0.1 -U payram -d payram -Atc \"$2\""; }
version_is() { [ "$(on 'curl -s http://127.0.0.1/api/v1/version')" = "{\"version\":\"$1\"}" ]; }
update() { on 'cd /root; bash setup_payram.sh --update --yes </dev/null' > "$WORK/$CASE.log" 2>&1; code=$?; }
said() { grep -q -- "$1" "$WORK/$CASE.log"; }
not_said() { ! said "$1"; }

# old_droplet COMMIT VERSION: a droplet that has been running, with one row of data.
old_droplet() {
  M="payram-test-droplet-$CASE"
  docker rm -fv "$M" >/dev/null 2>&1
  docker run -d --name "$M" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec "$IMAGE" >/dev/null
  local i; for i in $(seq 60); do on 'docker info' >/dev/null 2>&1 && break; sleep 1; done
  docker save "payramapp/payram:$2$ARCH" | docker exec -i "$M" docker load >/dev/null
  mkdir -p "$WORK/$CASE.files"; git -C "$DROPLET_REPO" archive "$1" files | tar -x -C "$WORK/$CASE.files"
  tar -C "$WORK/$CASE.files/files" --owner=0 --group=0 -cf - . 2>/dev/null | docker exec -i "$M" tar -C / --no-same-owner --no-overwrite-dir -xf - 2>/dev/null
  docker cp -q "$SETUP" "$M:/root/setup_payram.sh"
  # First boot pulls "latest", which is not the old version any more.
  on "ufw allow 22/tcp; ufw allow 80/tcp; ufw --force enable
    docker tag payramapp/payram:$2$ARCH payramapp/payram:latest
    printf '#!/bin/sh\n[ \"\$1\" = pull ] && exit 0\nexec /usr/bin/docker \"\$@\"\n' > /usr/local/sbin/docker
    chmod +x /usr/local/sbin/docker /usr/local/bin/payram-* /opt/payram/welcome.sh
    systemctl daemon-reload; systemctl enable payram.service
    bash /var/lib/cloud/scripts/per-instance/001-payram-first-boot.sh; rm /usr/local/sbin/docker
    chmod a+x /root/payram/log/supervisord; systemctl restart payram" >/dev/null 2>&1
  check "the old droplet runs" healthy
  query payram-mainnet 'create table marker(id int); insert into marker values (42)' >/dev/null
  key="$(on 'cat /root/payram/keys/install.key 2>/dev/null || sed -n "s/^AES_KEY=//p" /root/payram/payram.env')"
}
# What every PayRam server looks like.
is_normal_install() {
  check "update succeeded" test "$code" = 0
  check "PayRam is healthy" healthy
  check "on $NEW_VERSION" version_is "$NEW_VERSION"
  check "with its data" test "$(query payram 'select id from marker')" = 42
  check "and its own install key" test "$(on 'cat /root/.payram-core/keys/install.key')" = "$key"
  check "one container, called payram, that restarts by itself" on '[ "$(docker ps -aq | wc -l)" = 1 ] && [ "$(docker inspect -f "{{.HostConfig.RestartPolicy.Name}}" payram)" = unless-stopped ]'
  check "PayRam reaches the updater through the firewall" on 'docker exec payram wget -qO- -T 5 "http://$(ip -4 addr show docker0 | sed -n "s/.*inet \([0-9.]*\).*/\1/p"):2567/health"'
  check "no settings file with the key is left" on '! ls /root/.payram-core/payram.env /etc/payram/payram.env 2>/dev/null | grep . && grep -qx "AES_KEY=\"\"" /root/.payraminfo/config.env'
  check "the old service is gone" on '[ ! -e /etc/systemd/system/payram.service ] && [ ! -e /root/.payraminfo/.droplet-conversion ]'
  docker restart "$M" >/dev/null
  check "it comes back after a reboot" healthy
}
# As if nothing had been tried.
is_as_before() {
  check "the update reports a failure" test "$code" != 0
  check "PayRam is healthy" healthy
  check "on $OLD_VERSION" version_is "$OLD_VERSION"
  check "with its data" test "$(query payram-mainnet 'select id from marker')" = 42
  check "one container, the old one" on '[ "$(docker ps -aq | wc -l)" = 1 ] && docker inspect payram-mainnet'
  check "the old service starts at boot" on 'systemctl is-enabled payram'
  check "the data folder is in its old place" on '[ -d /root/payram/db ] && [ ! -L /root/payram ] && [ ! -e /root/.payram-core ]'
  check "no new settings are left" on '! ls -A /root/.payraminfo 2>/dev/null | grep .'
}
refuse_docker_run() { on "printf '#!/bin/sh\n[ \"\$1\" = run ] && exit 125\nexec /usr/bin/docker \"\$@\"\n' > /usr/local/sbin/docker; chmod +x /usr/local/sbin/docker"; }

case_oldest() {
  old_droplet "$OLDEST" "$OLD_VERSION"; on 'ufw allow 5432/tcp'; update; is_normal_install
  check "the database port is closed in the firewall" on '! ufw status | grep -q 5432'
}
case_newest() {
  old_droplet "$NEWEST" "$OLD_VERSION"; update; is_normal_install
  update; check "a second update converts nothing" not_said "older snapshot"; check "and succeeds" test "$code" = 0
}
case_undo() {
  old_droplet "$NEWEST" "$OLD_VERSION"
  # A newer image waits as "latest": going back must not start it.
  docker save "payramapp/payram:$NEW_VERSION$ARCH" | docker exec -i "$M" docker load >/dev/null
  on "docker tag payramapp/payram:$NEW_VERSION$ARCH payramapp/payram:latest"
  refuse_docker_run; sed_wait='sed -i "s/^HEALTH_WAIT_MINUTES=10/HEALTH_WAIT_MINUTES=3/" /root/setup_payram.sh'; on "$sed_wait"
  # The old service itself uses "docker run": allow it again once the undo starts.
  on 'while ! grep -qs "Putting this droplet back" /root/undo.log; do sleep 0.2; done; ln -sf /usr/bin/docker /usr/local/sbin/docker' &
  on 'cd /root; bash setup_payram.sh --update --yes </dev/null 2>&1 | tee /root/undo.log; exit ${PIPESTATUS[0]}' > "$WORK/$CASE.log" 2>&1; code=$?; wait $!
  check "it did try" said "Putting this droplet back"; is_as_before
}
case_unhealthy() {
  old_droplet "$OLDEST" "$OLD_VERSION"
  # The new container runs on the moved data but never answers.
  on "printf '#!/bin/sh\n[ \"\$1 \$2\" = \"exec payram\" ] && exit 1\nexec /usr/bin/docker \"\$@\"\n' > /usr/local/sbin/docker; chmod +x /usr/local/sbin/docker; sed -i 's/^HEALTH_WAIT_MINUTES=10/HEALTH_WAIT_MINUTES=1/' /root/setup_payram.sh"
  update; on 'rm /usr/local/sbin/docker'
  check "it did start and wait" said "did not answer after the change"; is_as_before
}
case_refused() {
  old_droplet "$NEWEST" "$OLD_VERSION"
  on 'echo MY_EXTRA=secret-value >> /etc/payram/payram.env; systemctl restart payram'; healthy
  update; check "it names the extra setting" said "setting MY_EXTRA"; check "not its value" not_said secret-value; is_as_before
  on 'sed -i /MY_EXTRA/d /etc/payram/payram.env; systemctl restart payram'; healthy
  on 'systemctl stop payram; mkdir -p /mnt/disk/db; cp -a /root/payram/db/. /mnt/disk/db/; mount --bind /mnt/disk/db /root/payram/db; systemctl start payram'; healthy
  update; check "data on its own disk is refused" said "on a disk of its own"; is_as_before
}
case_interrupted() {
  old_droplet "$NEWEST" "$OLD_VERSION"
  on 'cd /root; setsid bash setup_payram.sh --update --yes </dev/null >/root/hup.log 2>&1 & p=$!; until [ -L /root/payram ]; do sleep 0.2; done; kill -HUP $p; wait $p'; code=$?
  is_as_before
}
case_powerloss() {
  old_droplet "$OLDEST" "$OLD_VERSION"
  on 'cd /root; setsid bash setup_payram.sh --update --yes </dev/null >/dev/null 2>&1 & p=$!; until [ -L /root/payram ]; do sleep 0.1; done; kill -9 $p'
  docker restart -t 1 "$M" >/dev/null; sleep 8
  update; is_normal_install
}

[ $# -gt 0 ] || set -- oldest newest undo unhealthy refused interrupted powerloss
for CASE in "$@"; do
  declare -F "case_$CASE" >/dev/null || { echo "no such case: $CASE" >&2; exit 64; }
done
docker build -q -t "$IMAGE" "$HERE" >/dev/null || exit 1
for v in "$OLD_VERSION" "$NEW_VERSION"; do
  docker image inspect "payramapp/payram:$v$ARCH" >/dev/null 2>&1 || docker pull -q "payramapp/payram:$v$ARCH" >/dev/null || exit 1
done
for CASE in "$@"; do
  machines+=("payram-test-droplet-$CASE")
  ("case_$CASE" > "$WORK/$CASE.result" 2>&1) &
done
wait
for CASE in "$@"; do cat "$WORK/$CASE.result"; if grep -q '^FAIL' "$WORK/$CASE.result"; then tail -n 15 "$WORK/$CASE.log"; fi; done
! grep -q '^FAIL' "$WORK"/*.result
