# The droplet test's machine, with certbot and cron, and certbot pointed at the
# local stand-in for Let's Encrypt. Build tests/droplet's image first (run.sh does).
FROM payram-test/droplet
RUN apt-get update && apt-get install -y certbot cron && systemctl disable certbot.timer \
 && f="$(python3 -c 'import certbot._internal.constants as c; print(c.__file__)')" \
 && sed -i -E 's#https://acme(-staging)?-v02.api.letsencrypt.org/directory#https://pebble:14000/dir#' "$f" \
 && mkdir -p /etc/letsencrypt && echo "no-verify-ssl = true" > /etc/letsencrypt/cli.ini
