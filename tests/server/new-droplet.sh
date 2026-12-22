#!/usr/bin/env bash
# The first start of a new DigitalOcean droplet, on this very machine. Throw-away only.
set -uo pipefail
failed=0; check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   $what"; else echo "FAIL $what"; failed=1; fi; }
healthy() { for _ in $(seq 120); do curl -fsS -m 5 http://127.0.0.1/api/v1/health 2>/dev/null | grep -q '"status":"ok"' && return 0; sleep 1; done; return 1; }
version() { curl -s http://127.0.0.1/api/v1/version; }
BOOT=/var/lib/cloud/scripts/per-instance/001-payram-first-boot.sh
echo "--- building the image ($(. /etc/os-release; echo "$PRETTY_NAME") $(uname -m))"
cp -r droplet-repo/files/. /; mkdir -p /opt/payram
# The installer as it goes live, where payram.com's would be.
sed "s#https://payram.com/setup_payram.sh#file://$PWD/setup_payram.sh#" droplet-repo/scripts/payram-prep.sh > prep.sh
apt-get install -y -q ufw postgresql-client >/dev/null 2>&1
bash prep.sh > prep.log 2>&1; code=$?; check "the image builds with this installer" test "$code" = 0; [ "$code" = 0 ] || tail -5 prep.log
# As cloud-init runs it: root, no terminal, no sudo.
boot() { systemd-run --quiet --wait --pipe --setenv=PAYRAM_SETUP_URL="file://$PWD/setup_payram.sh" "$@" bash "$BOOT"; }
echo "--- first boot, with the managed database"
docker run -d --name db -e POSTGRES_PASSWORD='do_Pa$$:w0rd' -e POSTGRES_USER=doadmin -e POSTGRES_DB=defaultdb -p 25060:5432 -v "$PWD/tls:/tls" postgres:17 sh -c 'mkdir -p /c; openssl version >/dev/null 2>&1 || (apt-get update && apt-get install -y openssl) >/dev/null 2>&1; openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=db -keyout /c/k -out /c/c 2>/dev/null; chown -R postgres /c; chmod 600 /c/k; exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/c/c -c ssl_key_file=/c/k' >/dev/null
ip="$(ip -4 addr show docker0 | sed -n 's/.*inet \([0-9.]*\).*/\1/p')"; ufw allow in on docker0 >/dev/null
printf "db_protocol=postgresql\ndb_username=doadmin\ndb_password='do_Pa\$\$:w0rd'\ndb_host=%s\ndb_port=25060\ndb_database=defaultdb\n" "$ip" > /root/.digitalocean_dbaas_credentials
boot > boot.log 2>&1; code=$?
check "it succeeds" test "$code" = 0; [ "$code" = 0 ] || sed 's/\x1b\[[0-9;]*m//g' boot.log | grep -v '^ *$' | tail -25
check "PayRam is healthy" healthy; echo "     $(version)"
check "on the managed database, encrypted" test "$(docker exec db psql -U doadmin -d defaultdb -Atc "select bool_and(ssl) from pg_stat_ssl join pg_stat_activity using (pid) where client_addr is not null")" = t
check "the updater runs" systemctl is-active --quiet payram-updater
check "PayRam reaches the updater through the firewall" docker exec payram wget -qO- -T 5 "http://$ip:2567/health"
check "the log is private" test "$(stat -c %a /var/log/payram-first-boot.log)" = 600
check "no database password in it" bash -c "! grep -qF 'w0rd' /var/log/payram-first-boot.log"
check "ports: only 22, 80 and the updater from Docker" bash -c "! ufw status | grep -qE '5432|8080|443'"
echo "--- the same droplet from the merchant's own snapshot"
started="$(docker inspect -f '{{.State.StartedAt}}' payram)"; boot >/dev/null 2>&1
check "nothing is changed" test "$started" = "$(docker inspect -f '{{.State.StartedAt}}' payram)"
echo "--- banner"; TERM=xterm bash /etc/update-motd.d/99-image-readme 2>&1 | head -20
echo "--- after Docker restarts"; systemctl restart docker; docker start db >/dev/null; check "PayRam comes back" healthy
exit "$failed"
