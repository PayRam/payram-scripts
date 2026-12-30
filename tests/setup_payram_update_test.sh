#!/bin/bash
# Tests for the update path of setup_payram.sh: which version counts as
# "current", how a same-version run recreates the container, and which ports
# a recreated container publishes. They run the real functions against the
# stand-in docker, curl and df in tests/fake-bin, so no container, image or
# network is touched. Run them as a regular user, on every bash that merchants
# use (macOS ships bash 3.2):
#
#   bash tests/setup_payram_update_test.sh
#   BASH_BIN=/bin/bash bash tests/setup_payram_update_test.sh
#   SETUP_SCRIPT=/path/to/older/setup_payram.sh bash tests/setup_payram_update_test.sh
#   bash tests/setup_payram_update_test.sh test_new_setup_key   # only these
#   KEEP_TEST_DIR=1 bash tests/setup_payram_update_test.sh   # keep each case's output and docker calls
set -u

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SETUP_SCRIPT="${SETUP_SCRIPT:-$REPO_DIR/setup_payram.sh}"
BASH_BIN="${BASH_BIN:-bash}"

if [[ "$(id -u)" == "0" ]]; then
  echo "Run these tests as a regular user: as root, setup_payram.sh uses /root instead of the test's home."
  exit 1
fi

WORK_DIR="$(mktemp -d)"
if [[ -n "${KEEP_TEST_DIR:-}" ]]; then
  echo "Keeping test files in $WORK_DIR"
else
  trap 'rm -rf "$WORK_DIR"' EXIT
fi

# setup_payram.sh ends by calling main; a copy without that line can be sourced.
if [[ "$(grep -v '^[[:space:]]*$' "$SETUP_SCRIPT" | tail -1)" != 'main "$@"' ]]; then
  echo "$SETUP_SCRIPT no longer ends with 'main \"\$@\"'; update this test."
  exit 1
fi
LIB="$WORK_DIR/setup_payram_functions.sh"
sed '/^main "\$@"$/d' "$SETUP_SCRIPT" > "$LIB"

PASSED=0
FAILED=0
CASE=""
CASE_DIR=""
STATE=""
HOME_DIR=""
RC=0

# --- scenario setup -----------------------------------------------------------

# new_case NAME: a fresh docker state and home directory for one scenario.
new_case() {
  CASE="$1"
  CASE_DIR="$WORK_DIR/$CASE"
  STATE="$CASE_DIR/docker"
  HOME_DIR="$CASE_DIR/home"
  mkdir -p "$STATE/images" "$HOME_DIR/.payraminfo" "$CASE_DIR/bin"
  : > "$STATE/calls"
  # psql never reaches the network: a case that needs a server writes its own.
  printf '#!/bin/bash\nexit 2\n' > "$CASE_DIR/bin/psql"; chmod +x "$CASE_DIR/bin/psql"
}

# add_container IMAGE "PORT TOKENS" [stopped]. Its environment holds
# POSTGRES_SSLMODE=prefer, as every container this installer started has.
add_container() {
  local token
  mkdir -p "$STATE/container"
  printf '%s' "$1" > "$STATE/container/image"
  printf 'POSTGRES_SSLMODE=prefer\n' > "$STATE/container/env"
  : > "$STATE/container/ports"
  for token in $2; do printf '%s\n' "$token" >> "$STATE/container/ports"; done
  if [[ "${3:-running}" == "running" ]]; then touch "$STATE/container/running"; fi
}

# add_image_version REF VERSION: the image's org.opencontainers.image.version label.
add_image_version() {
  mkdir -p "$STATE/labels"
  printf '%s' "$2" > "$STATE/labels/$(printf '%s' "$1" | tr '/:@' '___')"
}

# add_image REF: a local image, named the way tests/fake-bin/docker names it.
add_image() {
  printf 'sha256:%s' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)" \
    > "$STATE/images/$(printf '%s' "$1" | tr '/:@' '___')"
}

# write_config IMAGE_TAG RETAINED_PORTS: config.env as setup_payram.sh writes it.
# RETAINED_PORTS "-" leaves the line out, like an install made before June 2026.
write_config() {
  mkdir -p "$HOME_DIR/.payram-core/db/postgres"
  echo 17 > "$HOME_DIR/.payram-core/db/postgres/PG_VERSION"
  {
    echo "IMAGE_TAG=\"$1\""
    echo 'NETWORK_TYPE="mainnet"'
    echo 'SERVER="PRODUCTION"'
    echo 'AES_KEY="test-aes-key"'
    if [[ "$2" != "-" ]]; then echo "RETAINED_PORTS=\"$2\""; fi
    echo 'DB_HOST="localhost"'
    echo 'DB_PORT="5432"'
    echo 'DB_NAME="payram"'
    echo 'DB_USER="payram"'
    echo 'DB_PASSWORD="test-db-password"'
    echo 'POSTGRES_SSLMODE="prefer"'
    echo 'SSL_CERT_PATH=""'
    echo 'SSL_MODE=""'
    echo 'OS_FAMILY="debian"'
    echo 'OS_DISTRO="ubuntu"'
    echo "ORIGINAL_USER=\"$(whoami)\""
    echo "PAYRAM_HOME=\"$HOME_DIR\""
  } > "$HOME_DIR/.payraminfo/config.env"
}

# set_config NAME VALUE: add a line to config.env; the last line wins when it is sourced.
set_config() { printf '%s="%s"\n' "$1" "$2" >> "$HOME_DIR/.payraminfo/config.env"; }

# Where the install key lives on the host (the bind mount of /root/payram).
KEYS_REL=".payram-core/keys"
keys_dir() { printf '%s' "$HOME_DIR/$KEYS_REL"; }
# add_key_file KEY [marker]: a keys folder as v3.14 leaves it.
add_key_file() {
  mkdir -p "$(keys_dir)"
  rm -f "$(keys_dir)/install.key"
  printf '%s' "$1" > "$(keys_dir)/install.key"
  chmod 0440 "$(keys_dir)/install.key"
  if [[ "${2:-}" == "marker" ]]; then : > "$(keys_dir)/.install-key-in-file"; fi
}
# add_marker: the container has stored the key itself.
add_marker() { mkdir -p "$(keys_dir)"; : > "$(keys_dir)/.install-key-in-file"; }
# add_legacy_aes_file KEY: ~/.payraminfo/aes/<key> as installers before v3.14 wrote it.
add_legacy_aes_file() {
  mkdir -p "$HOME_DIR/.payraminfo/aes"
  printf 'AES_KEY=%s\n' "$1" > "$HOME_DIR/.payraminfo/aes/$1"
  chmod 600 "$HOME_DIR/.payraminfo/aes/$1"
}
# add_container_env "NAME=value ...": the environment the existing container runs with.
add_container_env() {
  local pair
  mkdir -p "$STATE/container"
  for pair in "$@"; do printf '%s\n' "$pair" >> "$STATE/container/env"; done
}

# run_setup "CODE" KEYSTROKES [NEW_IMAGE_TAG]: runs CODE in a shell that has
# sourced setup_payram.sh with the same options main runs under. KEYSTROKES
# answer the prompts (printf format: "2\n\n" picks option 2, then Enter).
run_setup() {
  : > "$STATE/calls"
  # shellcheck disable=SC2059
  printf "$2" | FAKE_DOCKER_STATE="$STATE" PATH="$CASE_DIR/bin:$TESTS_DIR/fake-bin:$PATH" "$BASH_BIN" -c '
    set -euo pipefail
    source "$1"
    sleep() { :; }
    LOG_FILE="$2/setup.log"
    ORIGINAL_USER="$(whoami)"
    ORIGINAL_HOME="$3"
    NEW_IMAGE_TAG="$4"
    eval "$5"
  ' run_setup "$LIB" "$CASE_DIR" "$HOME_DIR" "${3:-}" "$1" > "$CASE_DIR/out" 2>&1
  RC=$?
}

run_update() { run_setup "update_payram_container" "$@"; }

# --- assertions ---------------------------------------------------------------

pass() { PASSED=$((PASSED + 1)); }
fail() {
  FAILED=$((FAILED + 1))
  echo "FAIL [$CASE] $*"
}

expect_rc() {
  if [[ "$RC" == "$1" ]]; then pass; else fail "exit status $RC, expected $1; last output: $(tail -3 "$CASE_DIR/out" | tr '\n' ' ' | cut -c1-300)"; fi
}
expect_called() {
  if grep -q -E -- "$1" "$STATE/calls"; then pass; else fail "no call matching: $1"; fi
}
expect_not_called() {
  if grep -q -E -- "$1" "$STATE/calls"; then
    fail "unexpected call: $(grep -E -- "$1" "$STATE/calls" | head -1 | cut -c1-160)"
  else
    pass
  fi
}
# expect_order A B: the first call matching A comes before the first matching B.
expect_order() {
  local a b
  a="$(grep -n -E -- "$1" "$STATE/calls" | head -1 | cut -d: -f1)"
  b="$(grep -n -E -- "$2" "$STATE/calls" | head -1 | cut -d: -f1)"
  if [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]]; then pass; else fail "expected '$1' (line ${a:-none}) before '$2' (line ${b:-none})"; fi
}
expect_output() {
  if grep -q -F -- "$1" "$CASE_DIR/out"; then pass; else fail "output lacks: $1"; fi
}
expect_no_output() {
  if grep -q -F -- "$1" "$CASE_DIR/out"; then fail "output has: $1"; else pass; fi
}
# expect_container IMAGE running|stopped, or expect_container none
expect_container() {
  if [[ "$1" == "none" ]]; then
    if [[ -d "$STATE/container" ]]; then fail "a container exists"; else pass; fi
    return
  fi
  local image="" status="none"
  if [[ -d "$STATE/container" ]]; then
    image="$(cat "$STATE/container/image")"
    status="stopped"
    if [[ -f "$STATE/container/running" ]]; then status="running"; fi
  fi
  if [[ "$image" == "$1" && "$status" == "$2" ]]; then pass; else fail "container is '$image' ($status), expected '$1' ($2)"; fi
}
# expect_ports "TOKENS": exactly these published ports, in any order.
expect_ports() {
  local actual expected
  actual="$(sort "$STATE/container/ports" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
  expected="$(printf '%s\n' $1 | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ *$//')"
  if [[ "$actual" == "$expected" ]]; then pass; else fail "published ports '$actual', expected '$expected'"; fi
}
expect_image() {
  if [[ -f "$STATE/images/$(printf '%s' "$1" | tr '/:@' '___')" ]]; then pass; else fail "image $1 is not local"; fi
}
expect_no_image() {
  if [[ -f "$STATE/images/$(printf '%s' "$1" | tr '/:@' '___')" ]]; then fail "image $1 is still local"; else pass; fi
}
# expect_config KEY VALUE: the value saved in config.env.
expect_config() {
  local actual
  actual="$(set +u; source "$HOME_DIR/.payraminfo/config.env"; eval "printf '%s' \"\${$1-<unset>}\"")"
  if [[ "$actual" == "$2" ]]; then pass; else fail "config.env $1='$actual', expected '$2'"; fi
}

# expect_config_ports "TOKENS": RETAINED_PORTS in config.env holds exactly these, in any order.
expect_config_ports() {
  local actual expected
  actual="$(set +u; source "$HOME_DIR/.payraminfo/config.env"; printf '%s\n' ${RETAINED_PORTS-<unset>} | sort | tr '\n' ' ' | sed 's/ *$//')"
  expected="$(printf '%s\n' $1 | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ *$//')"
  if [[ "$actual" == "$expected" ]]; then pass; else fail "config.env RETAINED_PORTS '$actual', expected '$expected'"; fi
}

file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
# expect_key_file VALUE: keys/install.key holds exactly VALUE.
expect_key_file() {
  local f actual
  f="$(keys_dir)/install.key"
  if [[ ! -f "$f" ]]; then fail "no $f"; return; fi
  actual="$(cat "$f")"
  if [[ "$actual" == "$1" ]]; then pass; else fail "install.key holds '$actual', expected '$1'"; fi
}
# expect_key_file_mode MODE: the mode of keys/install.key.
expect_key_file_mode() {
  local actual
  actual="$(file_mode "$(keys_dir)/install.key" 2>/dev/null)"
  if [[ "$actual" == "$1" ]]; then pass; else fail "install.key mode '$actual', expected '$1'"; fi
}
# expect_container_env NAME VALUE / expect_no_container_env NAME: what the
# container was started with (tests/fake-bin/docker records it).
expect_container_env() {
  if grep -q -x -F -- "$1=$2" "$STATE/container/env" 2>/dev/null; then pass; else fail "container env lacks $1=$2"; fi
}
expect_no_container_env() {
  if grep -q -E -- "^$1=" "$STATE/container/env" 2>/dev/null; then fail "container env has $1"; else pass; fi
}
# expect_no_secret_in_calls VALUE: the value is on no docker command line.
expect_no_secret_in_calls() {
  if grep -q -F -- "$1" "$STATE/calls"; then fail "docker was called with the secret on its command line"; else pass; fi
}

# --- scenarios ----------------------------------------------------------------
# Image references: the container is created from payramapp/payram:<tag>.
OLD="payramapp/payram:3.8.0"
CURRENT="payramapp/payram:3.10.0"
NEXT="payramapp/payram:3.11.0"
LEGACY_PORTS="5432:5432 80:80 443:443 8080:8080 8443:8443"
WEB_PORTS="80:80 443:443 8080:8080 8443:8443"

# Audit F1. Installed with 3.8.0, updated to 3.10.0 from the dashboard (which
# never writes config.env), still publishing 5432. "Keep current version"
# must keep 3.10.0, not start 3.8.0 on a database 3.10.0 already migrated.
test_keep_version_uses_running_tag() {
  new_case keep-version-uses-running-tag
  write_config 3.8.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  add_image "$CURRENT"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_output "Keep current version: 3.10.0"
  expect_output "config.env recorded PayRam 3.8.0"
  expect_container "$CURRENT" running
  expect_ports "$WEB_PORTS"
  expect_config IMAGE_TAG 3.10.0
  expect_config_ports "$WEB_PORTS"
  expect_not_called "^docker (pull|rmi)"
  expect_not_called "3\.8\.0"
  expect_not_called "run-implicit-pull"
}

# The real version is saved before anything else happens, even on cancel, so
# a later run that finds no container still knows which version PayRam ran.
# An install made before June 2026 has no RETAINED_PORTS yet: the save must
# record the container's real ports, not invent "80:80".
test_cancel_saves_running_tag() {
  new_case cancel-saves-running-tag
  write_config 3.8.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  add_image "$CURRENT"
  run_update "3\n" 3.11.0
  expect_rc 0
  expect_config IMAGE_TAG 3.10.0
  expect_config_ports "$WEB_PORTS"
  expect_container "$CURRENT" running
  expect_ports "$LEGACY_PORTS"
  expect_not_called "^docker (stop|rm|rmi|pull|run|restart)"
}

# A digest-only image reference has no version to read: config.env stays the
# source of truth and the merchant is told why.
test_digest_reference_falls_back_to_config() {
  new_case digest-reference-falls-back
  write_config 3.10.0 "$WEB_PORTS"
  add_container "payramapp/payram@sha256:0123456789abcdef" "$WEB_PORTS"
  run_update "3\n" 3.11.0
  expect_rc 0
  expect_output "Keep current version: 3.10.0"
  expect_output "has no payramapp/payram version tag"
  expect_config IMAGE_TAG 3.10.0
}

# The version is read only from a payramapp/payram reference, in every form
# docker records it; anything else falls back to config.env.
test_image_tag_reference_forms() {
  local ref expected actual
  new_case image-tag-reference-forms
  for ref in \
    "payramapp/payram:3.10.0=3.10.0" \
    "payramapp/payram:3.10.0-arm64=3.10.0-arm64" \
    "docker.io/payramapp/payram:3.10.0=3.10.0" \
    "payramapp/payram:3.10.0@sha256:0123=3.10.0" \
    "payramapp/payram@sha256:0123=" \
    "payramapp/payram=" \
    "sha256:4b1e0c7d9a2f=" \
    "localhost:5000/payram:3.10.0=" \
    "payram-e2e/payram:99.0.1-arm64=" \
    'payramapp/payram:3.10.0$(id)='; do
    expected="${ref##*=}"
    ref="${ref%=*}"
    run_setup "payram_image_tag '$ref'" ""
    actual="$(cat "$CASE_DIR/out")"
    if [[ "$RC" == "0" && "$actual" == "$expected" ]]; then pass; else fail "tag of '$ref' read as '$actual' (exit $RC), expected '$expected'"; fi
  done
  add_container "$CURRENT" ""
  run_setup "detect_container_image" ""
  if [[ "$RC" == "0" && "$(cat "$CASE_DIR/out")" == "$CURRENT" ]]; then pass; else fail "detect_container_image gave '$(cat "$CASE_DIR/out")'"; fi
  rm -rf "$STATE/container"
  run_setup "detect_container_image" ""
  if [[ "$RC" == "0" && -z "$(cat "$CASE_DIR/out")" ]]; then pass; else fail "no container should give no image (exit $RC)"; fi
}

# Audit F2. Same version, image on disk, 5432 published: recreate from the
# local image. Nothing is downloaded and no image is deleted.
test_same_version_recreates_from_local_image() {
  new_case same-version-local-image
  write_config 3.10.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  add_image "$CURRENT"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_container "$CURRENT" running
  expect_ports "$WEB_PORTS"
  expect_image "$CURRENT"
  expect_not_called "^docker (pull|rmi)"
  expect_not_called "run-implicit-pull"
}

# Same version, image missing: download it while the old container still runs.
test_same_version_pulls_missing_image_first() {
  new_case same-version-pulls-first
  write_config 3.10.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_order "^docker pull $CURRENT" "^docker stop .*payram"
  expect_order "^docker pull $CURRENT" "^docker rm"
  expect_container "$CURRENT" running
  expect_ports "$WEB_PORTS"
  expect_not_called "^docker rmi"
}

# The download fails (Docker Hub rate limit): stop there, old container untouched.
test_same_version_pull_failure_keeps_container() {
  new_case same-version-pull-failure
  write_config 3.10.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  FAKE_PULL_FAIL=1 run_update "2\n\n" 3.11.0
  expect_rc 1
  expect_container "$CURRENT" running
  expect_ports "$LEGACY_PORTS"
  expect_not_called "^docker (stop|rm|rmi|run)"
  expect_output "toomanyrequests"
  expect_output "container is untouched"
  expect_no_output "updated successfully"
}

# A re-run after an earlier failed update left no container: the same-version
# choice starts PayRam from the local image instead of restarting nothing.
test_rerun_without_container_starts_local_image() {
  new_case rerun-no-container-local-image
  write_config 3.10.0 "$WEB_PORTS"
  add_image "$CURRENT"
  run_update "y\n2\n\n" 3.11.0
  expect_rc 0
  expect_output "no PayRam container"
  expect_container "$CURRENT" running
  expect_ports "$WEB_PORTS"
  expect_not_called "^docker (restart|pull|rmi)"
  expect_not_called "run-implicit-pull"
}

# Same, but the image is gone too: download it, then start it.
test_rerun_without_container_or_image_pulls() {
  new_case rerun-no-container-no-image
  write_config 3.10.0 "$WEB_PORTS"
  run_update "y\n2\n\n" 3.11.0
  expect_rc 0
  expect_order "^docker pull $CURRENT" "^docker run"
  expect_container "$CURRENT" running
  expect_not_called "^docker restart"
}

# Same, and the download fails: report failure, never success.
test_rerun_without_container_pull_failure() {
  new_case rerun-no-container-pull-failure
  write_config 3.10.0 "$WEB_PORTS"
  FAKE_PULL_FAIL=1 run_update "y\n2\n\n" 3.11.0
  expect_rc 1
  expect_container none
  expect_not_called "^docker (restart|run)"
  expect_no_output "restarted on"
  expect_no_output "updated successfully"
}

# Same version without 5432: a plain restart, as before.
test_same_version_restart() {
  new_case same-version-restart
  write_config 3.10.0 "$WEB_PORTS"
  add_container "$CURRENT" "$WEB_PORTS"
  add_image "$CURRENT"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_called "^docker restart payram"
  expect_not_called "^docker (stop|rm|rmi|pull|run)"
  expect_output "PayRam restarted on 3.10.0"
}

# Same version, container stopped: it is started again, nothing else changes.
test_same_version_starts_stopped_container() {
  new_case same-version-stopped
  write_config 3.10.0 "$WEB_PORTS"
  add_container "$CURRENT" "$WEB_PORTS" stopped
  add_image "$CURRENT"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_called "^docker start payram"
  expect_not_called "^docker (stop|rm|rmi|pull|run)"
  expect_container "$CURRENT" running
}

# The restart fails: no success message.
test_same_version_restart_failure() {
  new_case same-version-restart-failure
  write_config 3.10.0 "$WEB_PORTS"
  add_container "$CURRENT" "$WEB_PORTS"
  FAKE_RESTART_FAIL=1 run_update "2\n\n" 3.11.0
  expect_rc 1
  expect_no_output "PayRam restarted on"
}

# Same-version recreate where the new container cannot start (port taken).
test_same_version_run_failure_reports_failure() {
  new_case same-version-run-failure
  write_config 3.10.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  add_image "$CURRENT"
  FAKE_RUN_FAIL=1 run_update "2\n\n" 3.11.0
  expect_rc 1
  expect_output "PayRam container failed to start"
  expect_no_output "updated successfully"
}

# A version update downloads the new image before touching the old container,
# then removes the images it no longer needs.
test_version_update_pulls_first_then_cleans() {
  new_case version-update
  write_config 3.10.0 -
  add_container "$CURRENT" "$LEGACY_PORTS"
  add_image "$CURRENT"
  add_image "$OLD"
  run_update "1\n\n" 3.11.0
  expect_rc 0
  expect_order "^docker pull $NEXT" "^docker stop .*payram"
  expect_container "$NEXT" running
  expect_ports "$WEB_PORTS"
  expect_config IMAGE_TAG 3.11.0
  expect_image "$NEXT"
  expect_no_image "$CURRENT"
  expect_no_image "$OLD"
}

# A version update whose download fails leaves the old version running.
test_version_update_pull_failure_keeps_container() {
  new_case version-update-pull-failure
  write_config 3.10.0 "$WEB_PORTS"
  add_container "$CURRENT" "$WEB_PORTS"
  add_image "$CURRENT"
  FAKE_PULL_FAIL=1 run_update "1\n\n" 3.11.0
  expect_rc 1
  expect_container "$CURRENT" running
  expect_image "$CURRENT"
  expect_config IMAGE_TAG 3.10.0
  expect_not_called "^docker (stop|rm|rmi|run)"
}

# Audit F4. A container whose only published port was the database port is
# recreated publishing nothing, and stays that way on the next update.
test_only_database_port_publishes_nothing() {
  new_case only-database-port
  write_config 3.10.0 -
  add_container "$CURRENT" "127.0.0.1:5432:5432"
  add_image "$CURRENT"
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_container "$CURRENT" running
  expect_ports ""
  expect_not_called "^docker run .*--publish"
  expect_output "Publishing no ports"
  expect_config RETAINED_PORTS ""
  # The next update finds no published port and an empty saved list.
  run_update "2\n\n" 3.11.0
  expect_rc 0
  expect_not_called "^docker run .*--publish"
  expect_ports ""
}

# The historical port set is still the fallback when nothing is known at all.
test_legacy_fallback_when_nothing_is_known() {
  new_case legacy-fallback
  write_config 3.10.0 -
  add_image "$CURRENT"
  run_update "y\n2\n\n" 3.11.0
  expect_rc 0
  expect_ports "$WEB_PORTS"
  expect_config_ports "$WEB_PORTS"
}

# The SSL wizard recreates through reconfigure_container: an empty port list
# must not crash bash 3.2 (an empty array under set -u) after the old
# container is gone.
test_reconfigure_with_no_ports() {
  new_case reconfigure-no-ports
  write_config 3.10.0 ""
  add_container "$CURRENT" ""
  add_image "$CURRENT"
  run_setup "get_payram_directories; load_configuration; reconfigure_container" ""
  expect_rc 0
  expect_container "$CURRENT" running
  expect_ports ""
}

# A fresh install still publishes the install-time mapping.
test_fresh_install_publishes_primary_mapping() {
  new_case fresh-install
  write_config 3.10.0 -
  run_setup "get_payram_directories; load_configuration; PRIMARY_PORT_MAPPING='80:80 443:443'; deploy_payram_container" ""
  expect_rc 0
  expect_container "$CURRENT" running
  expect_ports "80:80 443:443"
  expect_order "^docker pull $CURRENT" "^docker run"
}

# --- v3.14: the install key and the optional container settings ----------------
SECURITY_IMAGE="payramapp/payram:3.14.0"
V312="payramapp/payram:3.12.0"
KEY="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

# A new install writes the key it generates to keys/install.key (mode 0400),
# starts the container without AES_KEY, creates no file named after the key,
# and publishes neither 5432 nor 8080.
test_new_install_writes_key_file_and_no_aes_env() {
  local key
  new_case new-install-key-file
  write_config 3.14.0 -
  set_config AES_KEY ""
  run_setup "get_payram_directories; load_configuration; PRIMARY_PORT_MAPPING='80:80 443:443'; deploy_payram_container" "\n"
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  key="$(cat "$(keys_dir)/install.key" 2>/dev/null)"
  if [[ "$key" =~ ^[0-9a-f]{64}$ ]]; then pass; else fail "install.key does not hold a 64-digit hex key: '$key'"; fi
  expect_key_file_mode 400
  expect_not_called "AES_KEY"
  expect_no_container_env AES_KEY
  expect_no_secret_in_calls "$key"
  expect_not_called "test-db-password"
  expect_config AES_KEY ""
  if [[ -e "$HOME_DIR/.payraminfo/aes" ]]; then fail "a file named after the key was created in ~/.payraminfo/aes"; else pass; fi
  expect_ports "80:80 443:443"
  expect_not_called "--publish [^ ]*8080"
  expect_not_called "--publish [^ ]*5432"
  expect_no_container_env PAYRAM_API_LISTEN
  expect_no_output "quantum"
}

# An existing install keeps its key in config.env and in ~/.payraminfo/aes/<key>.
# The first v3.14 update saves it to keys/install.key and leaves the old file
# in place. Core adopts a key file that is already there, so a v3.14 image is
# never handed the key: it must not end up in `docker inspect`. config.env
# stops carrying it as soon as the key file exists.
test_existing_install_migrates_old_key_file() {
  new_case migrate-old-key-file
  write_config 3.12.0 "$WEB_PORTS"
  set_config AES_KEY "$KEY"
  add_legacy_aes_file "$KEY"
  add_container "$V312" "$WEB_PORTS"
  add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  expect_key_file "$KEY"
  expect_key_file_mode 400
  if [[ "$(cat "$HOME_DIR/.payraminfo/aes/$KEY")" == "AES_KEY=$KEY" ]]; then pass; else fail "the old key file was changed"; fi
  expect_not_called "AES_KEY"
  expect_no_container_env AES_KEY
  expect_no_secret_in_calls "$KEY"
  expect_config AES_KEY ""
}

# Once the container has stored the key (the marker exists), it is not passed
# again and config.env stops carrying it.
test_key_is_not_passed_after_the_container_stored_it() {
  new_case key-not-passed-after-marker
  write_config 3.14.0 "$WEB_PORTS"
  set_config AES_KEY "$KEY"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_image "$SECURITY_IMAGE"
  run_update "1\n\n" 3.14.1
  expect_rc 0
  expect_container "payramapp/payram:3.14.1" running
  expect_not_called "AES_KEY"
  expect_no_container_env AES_KEY
  expect_config AES_KEY ""
  expect_key_file "$KEY"
}

# The key of an install whose config.env lost it is found in the single old
# key file; PayRam is never started with a freshly generated key instead.
test_key_recovered_from_old_key_file_when_config_lacks_it() {
  new_case key-from-old-file
  write_config 3.12.0 "$WEB_PORTS"
  set_config AES_KEY ""
  add_legacy_aes_file "$KEY"
  add_container "$V312" "$WEB_PORTS"
  add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_key_file "$KEY"
  expect_no_container_env AES_KEY
  expect_no_output "Generating secure AES-256"
}

# keys/install.key is what PayRam reads: when it differs from the saved key,
# it wins, is never overwritten, and the merchant is told.
test_key_file_wins_over_saved_key() {
  new_case key-file-wins
  write_config 3.14.0 "$WEB_PORTS"
  set_config AES_KEY "saved-key-that-differs"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_image "$SECURITY_IMAGE"
  run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_output "differs from"
  expect_key_file "$KEY"
  expect_no_secret_in_calls "saved-key-that-differs"
}

# An image older than v3.14 reads the key from its environment only, so it is
# handed over (by name) even when the key file already exists.
test_image_older_than_security_release_still_gets_the_key() {
  new_case old-image-gets-key
  write_config 3.11.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "payramapp/payram:3.11.0" "$WEB_PORTS"
  add_image "payramapp/payram:3.11.0"
  run_update "1\n\n" 3.12.0
  expect_rc 0
  expect_container "$V312" running
  expect_container_env AES_KEY "$KEY"
  expect_no_secret_in_calls "$KEY"
}

# 3.13.x is the Smart Bridge hotfix line (3.12.0 plus one fix, released
# 2026-12-09); the security release is 3.14.0. A 3.13 image reads the install
# key only from its environment, has no prepare-rollback, and still listens on
# all interfaces, so it is treated exactly like 3.12: handed AES_KEY, never sent
# prepare-rollback or cancel-rollback, and no PAYRAM_API_LISTEN is carried.
test_smart_bridge_hotfix_line_is_treated_as_before_the_security_release() {
  local hotfix_image="payramapp/payram:3.13.0"

  # 3.12 -> 3.13.0 (tag and label 3.13.0, as published): the key goes in.
  new_case hotfix-3-13-from-3-12-gets-the-key
  write_config 3.12.0 "$WEB_PORTS"
  set_config AES_KEY "$KEY"
  add_legacy_aes_file "$KEY"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  add_image_version "$hotfix_image" 3.13.0
  run_update "1\n\n" 3.13.0
  expect_rc 0
  expect_container "$hotfix_image" running
  expect_container_env AES_KEY "$KEY"
  expect_no_secret_in_calls "$KEY"
  expect_not_called '/payram (prepare|cancel)-rollback'
  expect_no_container_env PAYRAM_API_LISTEN
  expect_no_output "publishes port 8080"

  # "latest" whose label says 3.13.0 is judged by the label, not the tag.
  new_case hotfix-3-13-latest-by-label-gets-the-key
  write_config 3.12.0 "$WEB_PORTS"
  add_key_file "$KEY"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  add_image "payramapp/payram:latest"; add_image_version "payramapp/payram:latest" 3.13.0
  run_update "1\n\n" latest
  expect_rc 0
  expect_container_env AES_KEY "$KEY"
  expect_not_called '/payram (prepare|cancel)-rollback'
  expect_no_container_env PAYRAM_API_LISTEN

  # A running 3.13 going to 3.12 or to a later 3.13 is not a step back over the
  # security release: no prepare-rollback, even with a stale marker in keys/.
  local target
  for target in 3.12.0 3.13.1; do
    new_case "hotfix-3-13-to-$target-is-not-a-rollback"
    write_config 3.13.0 "$WEB_PORTS"
    add_key_file "$KEY" marker
    add_container "$hotfix_image" "$WEB_PORTS"; add_image "$hotfix_image"; add_image_version "$hotfix_image" 3.13.0
    run_update "1\n\n" "$target"
    expect_rc 0
    expect_container "payramapp/payram:$target" running
    expect_container_env AES_KEY "$KEY"
    expect_not_called '/payram (prepare|cancel)-rollback'
    expect_no_output "is not running"
  done

  # 3.13 -> 3.14 is the move onto the security release: no key in the
  # environment, 8080 is carried, nothing to roll back.
  new_case hotfix-3-13-to-security-release
  write_config 3.13.0 "$WEB_PORTS"
  add_key_file "$KEY"
  add_container "$hotfix_image" "$WEB_PORTS"; add_image "$hotfix_image"; add_image_version "$hotfix_image" 3.13.0
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  expect_no_container_env AES_KEY
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_output "publishes port 8080"
  expect_not_called '/payram (prepare|cancel)-rollback'

  # 3.14 -> 3.13.0 IS a step back: prepare-rollback runs once, in the running
  # 3.14 container, before it is stopped, and the 3.13.0 container gets the key.
  new_case security-release-to-hotfix-3-13-prepares-first
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  add_image_version "$hotfix_image" 3.13.0
  run_update "1\n\n" 3.13.0
  expect_rc 0
  if [[ "$(grep -c -E '^docker exec payram /payram prepare-rollback$' "$STATE/calls")" == 1 ]]; then pass; else fail "prepare-rollback did not run exactly once"; fi
  expect_order '/payram prepare-rollback' '^docker stop'
  expect_order '/payram prepare-rollback' "^docker run .*$hotfix_image"
  expect_container "$hotfix_image" running
  expect_container_env AES_KEY "$KEY"
}

# The three optional settings reach the container, by name (a lookup URL can
# carry a token), are saved in config.env, and survive the next update and the
# SSL wizard's recreate without being set again.
test_optional_settings_reach_the_container_and_survive_updates() {
  new_case optional-settings
  local url='https://geo.example/{ip}?token=s3cret'
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_image "$SECURITY_IMAGE"
  PAYRAM_API_LISTEN=0.0.0.0 PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS=true PAYRAM_GEO_LOOKUP_URL="$url" \
    run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_container_env PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS true
  expect_container_env PAYRAM_GEO_LOOKUP_URL "$url"
  expect_called "^docker run .* -e PAYRAM_API_LISTEN( |$)"
  expect_no_secret_in_calls "s3cret"
  expect_config PAYRAM_API_LISTEN 0.0.0.0
  expect_config PAYRAM_GEO_LOOKUP_URL "$url"
  # The next update, with nothing set in the environment.
  run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_container_env PAYRAM_GEO_LOOKUP_URL "$url"
  # The SSL wizard recreates from config.env.
  run_setup "get_payram_directories; load_configuration; reconfigure_container" ""
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_container_env PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS true
  expect_container_env PAYRAM_GEO_LOOKUP_URL "$url"
  # Settings left out stay out: a new install gets PayRam's defaults.
  new_case optional-settings-unset
  write_config 3.14.0 "80:80 443:443"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "80:80 443:443"
  add_image "$SECURITY_IMAGE"
  run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
  expect_no_container_env PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS
  expect_no_container_env PAYRAM_GEO_LOOKUP_URL
  expect_not_called "PAYRAM_API_LISTEN"
}

# A container already started with a setting (for example after a dashboard
# update) keeps it when the installer recreates it and config.env has none.
test_optional_settings_are_kept_from_the_running_container() {
  new_case optional-settings-from-container
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_container_env "PATH=/usr/bin" "PAYRAM_API_LISTEN=0.0.0.0"
  add_image "$SECURITY_IMAGE"
  run_update "1\n\n" 3.14.1
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_config PAYRAM_API_LISTEN 0.0.0.0
}

# config.env is sourced as root on every run: a value that could carry shell
# syntax is refused before anything is stopped, and never reaches the file.
test_unsafe_optional_setting_is_refused_before_anything_changes() {
  local bad
  new_case unsafe-optional-setting
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_image "$SECURITY_IMAGE"
  for bad in '0.0.0.0"; touch '"$CASE_DIR"'/pwned; "' '$(touch '"$CASE_DIR"'/pwned)' 'a b'; do
    PAYRAM_API_LISTEN="$bad" run_update "2\n\n" 3.14.0
    expect_rc 1
    expect_not_called "^docker (stop|rm|run|restart)"
    expect_container "$SECURITY_IMAGE" running
    expect_config PAYRAM_API_LISTEN "<unset>"
    if [[ -e "$CASE_DIR/pwned" ]]; then fail "a setting value was executed"; else pass; fi
  done
  PAYRAM_GEO_LOOKUP_URL='http://x/$(id)' run_update "2\n\n" 3.14.0
  expect_rc 1
  expect_not_called "^docker (stop|rm|run|restart)"
}

# The installer no longer calls its randomness "quantum-secure".
test_no_quantum_wording() {
  new_case no-quantum-wording
  if grep -n -i "quantum" "$SETUP_SCRIPT" > "$CASE_DIR/quantum" 2>&1; then
    fail "setup_payram.sh still says: $(head -1 "$CASE_DIR/quantum")"
  else
    pass
  fi
}

# One rule decides whether an image is older than v3.14: its version label
# first, its numeric tag second. "latest" is whatever its label says; with no
# label and no numeric tag nothing is known, and the image is treated as old
# (it is handed the key, so it still starts) with a warning.
test_image_version_rule_label_first_then_tag() {
  local case_name ref label tag expected out
  new_case image-version-rule
  for case_name in \
    "latest|3.14.0|latest|NO" \
    "latest|3.12.0|latest|YES" \
    "latest|3.14.0-arm64|latest-arm64|NO" \
    "latest|3.12.0-arm64|latest-arm64|YES" \
    "latest||latest|YES" \
    "3.14.0||3.14.0|NO" \
    "3.12.0||3.12.0|YES" \
    "v3.14.1||v3.14.1|NO" \
    "3.14.0|3.12.0|3.14.0|YES" \
    "3.12.0|3.14.0|3.12.0|NO" \
    "3.13.0||3.13.0|YES" \
    "v3.13.9||v3.13.9|YES" \
    "latest|3.13.0|latest|YES" \
    "latest|3.13.0-arm64|latest-arm64|YES" \
    "3.14.0|3.13.0|3.14.0|YES" \
    "3.13.0|3.14.0|3.13.0|NO" \
    "3.20.0||3.20.0|NO" \
    "4.0.0||4.0.0|NO" \
    "3.9.0||3.9.0|YES" \
    "main||main|YES"; do
    # fields: (unused)|version label|tag|expected: does the container need AES_KEY?
    label="$(printf '%s' "$case_name" | cut -d'|' -f2)"
    tag="$(printf '%s' "$case_name" | cut -d'|' -f3)"
    expected="$(printf '%s' "$case_name" | cut -d'|' -f4)"
    ref="payramapp/payram:$tag"
    rm -rf "$STATE/images" "$STATE/labels"; mkdir -p "$STATE/images"
    add_image "$ref"
    if [[ -n "$label" ]]; then add_image_version "$ref" "$label"; fi
    add_key_file "$KEY" marker
    run_setup "get_payram_directories; AES_KEY=$KEY; IMAGE_TAG='$tag'; if install_key_env_needed; then echo YES; else echo NO; fi" ""
    out="$(grep -E '^(YES|NO)$' "$CASE_DIR/out" | tail -1)"
    if [[ "$out" == "$expected" ]]; then pass; else fail "image '$tag' with label '${label:-none}': needs key $out, expected $expected"; fi
  done
}

test_unknown_image_version_warns() {
  new_case unknown-image-version
  add_image "payramapp/payram:latest"
  add_key_file "$KEY" marker
  run_setup "get_payram_directories; AES_KEY=$KEY; IMAGE_TAG=latest; install_key_env_needed || true" ""
  expect_output "Cannot tell which PayRam version payramapp/payram:latest is"
}

# The old key-named file ~/.payraminfo/aes/<key> is offered for secure removal
# once the container has stored the key (marker) and the key file holds the
# same value. Enter means yes; --yes (ASSUME_YES) skips the question. It is
# never removed when the values differ, the key file is missing or empty, the
# marker is missing, or nobody answered.
expect_old_key_file() {
  if [[ -f "$HOME_DIR/.payraminfo/aes/$1" ]]; then if [[ "$2" == kept ]]; then pass; else fail "the old key file is still there"; fi
  else if [[ "$2" == removed ]]; then pass; else fail "the old key file was removed"; fi; fi
}
test_old_key_file_removal_offer() {
  new_case old-key-file-removal
  add_legacy_aes_file "$KEY"; add_key_file "$KEY" marker
  run_setup "get_payram_directories; offer_old_key_file_removal" "\n"
  expect_rc 0
  expect_output "still holds the install key"
  expect_no_output "$KEY"
  expect_old_key_file "$KEY" removed
  if [[ -d "$HOME_DIR/.payraminfo/aes" ]]; then fail "the empty aes folder is still there"; else pass; fi
  expect_key_file "$KEY"

  new_case old-key-file-removal-declined
  add_legacy_aes_file "$KEY"; add_key_file "$KEY" marker
  run_setup "get_payram_directories; offer_old_key_file_removal" "n\n"
  expect_old_key_file "$KEY" kept

  new_case old-key-file-removal-no-answer
  add_legacy_aes_file "$KEY"; add_key_file "$KEY" marker
  run_setup "get_payram_directories; offer_old_key_file_removal" ""
  expect_old_key_file "$KEY" kept

  new_case old-key-file-removal-yes-flag
  add_legacy_aes_file "$KEY"; add_key_file "$KEY" marker
  run_setup "get_payram_directories; ASSUME_YES=true; offer_old_key_file_removal" ""
  expect_no_output "still holds the install key"
  expect_old_key_file "$KEY" removed

  new_case old-key-file-removal-values-differ
  add_legacy_aes_file "$KEY"; add_key_file "another-key" marker
  run_setup "get_payram_directories; ASSUME_YES=true; offer_old_key_file_removal" ""
  expect_old_key_file "$KEY" kept
  expect_key_file "another-key"

  new_case old-key-file-removal-key-file-missing
  add_legacy_aes_file "$KEY"; add_marker
  run_setup "get_payram_directories; ASSUME_YES=true; offer_old_key_file_removal" ""
  expect_old_key_file "$KEY" kept

  new_case old-key-file-removal-key-file-empty
  add_legacy_aes_file "$KEY"; add_key_file "" marker
  run_setup "get_payram_directories; ASSUME_YES=true; offer_old_key_file_removal" ""
  expect_old_key_file "$KEY" kept

  new_case old-key-file-removal-no-marker
  add_legacy_aes_file "$KEY"; add_key_file "$KEY"
  run_setup "get_payram_directories; ASSUME_YES=true; offer_old_key_file_removal" ""
  expect_old_key_file "$KEY" kept
}

# An update ends with the offer, and --yes is documented.
test_update_offers_old_key_file_removal_and_yes_flag_is_documented() {
  new_case update-removal-offer
  write_config 3.14.0 "$WEB_PORTS"
  add_legacy_aes_file "$KEY"; add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"
  run_setup "ASSUME_YES=true; update_payram_container" "1\n\n" 3.14.1
  expect_rc 0
  expect_container "payramapp/payram:3.14.1" running
  expect_old_key_file "$KEY" removed
  if bash "$SETUP_SCRIPT" --help | grep -q -- "--yes"; then pass; else fail "--help does not mention --yes"; fi
}

# v3.14 binds the API to 127.0.0.1 unless PAYRAM_API_LISTEN says otherwise. An
# install whose container publishes 8080 would stop answering there (and the
# update would be judged failed), so it keeps PAYRAM_API_LISTEN=0.0.0.0 with a
# notice. Only a target image of v3.14 or newer is affected; a new install, an
# install that publishes no 8080, an explicit setting and an older target are
# left alone.
test_api_listen_is_carried_for_installs_that_publish_8080() {
  new_case api-listen-carried
  write_config 3.12.0 "$WEB_PORTS"
  add_key_file "$KEY"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_config PAYRAM_API_LISTEN 0.0.0.0
  expect_output "publishes port 8080"
  # The next update keeps it without the notice being needed again.
  run_update "1\n\n" 3.14.1
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0

  new_case api-listen-not-carried-without-8080
  write_config 3.12.0 "80:80 443:443"
  add_container "$V312" "80:80 443:443"; add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
  expect_no_output "publishes port 8080"

  new_case api-listen-not-carried-to-an-older-image
  write_config 3.11.0 "$WEB_PORTS"
  add_container "payramapp/payram:3.11.0" "$WEB_PORTS"; add_image "payramapp/payram:3.11.0"
  run_update "1\n\n" 3.12.0
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN

  new_case api-listen-explicit-setting-wins
  write_config 3.12.0 "$WEB_PORTS"
  set_config PAYRAM_API_LISTEN 127.0.0.1
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 127.0.0.1
  expect_no_output "publishes port 8080"

  # An install already on v3.14 or newer is never changed: one that closed 8080
  # (or whose container lost the setting) is not reopened by a later update.
  new_case api-listen-already-on-security-release-is-never-changed
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
  run_update "1\n\n" 3.14.1
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
  expect_no_output "publishes port 8080"

  # An empty setting counts as unset (config.env keeps the line, empty).
  new_case api-listen-empty-counts-as-unset
  write_config 3.12.0 "$WEB_PORTS"
  set_config PAYRAM_API_LISTEN ""
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0

  # A non-empty setting of any value wins.
  new_case api-listen-other-value-wins
  write_config 3.12.0 "$WEB_PORTS"
  set_config PAYRAM_API_LISTEN "10.0.0.5"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 10.0.0.5

  # The version of a "latest" image comes from its label.
  new_case api-listen-latest-by-label
  write_config 3.12.0 "$WEB_PORTS"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  add_image "payramapp/payram:latest"; add_image_version "payramapp/payram:latest" 3.14.0
  run_update "1\n\n" latest
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
}

# An install with no saved ports and no container (an earlier update stopped
# part-way) gets the legacy fallback set, which includes 8080: the carry applies
# to what is really published, not only to saved or running ports. The SSL
# wizard's recreate builds its ports before the carry too.
test_api_listen_is_carried_for_the_fallback_port_set() {
  new_case api-listen-fallback-ports
  write_config 3.12.0 "-"
  add_key_file "$KEY"
  add_image "$V312"
  run_update "y\n1\n\n" 3.14.0
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  expect_ports "80:80 443:443 8080:8080 8443:8443"
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0
  expect_output "publishes port 8080"
  expect_output "API port open"

  # The SSL wizard's recreate keeps what the install already carries and adds nothing.
  new_case api-listen-reconfigure-keeps-the-saved-value
  write_config 3.14.0 "$WEB_PORTS"
  set_config PAYRAM_API_LISTEN 0.0.0.0
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_setup "get_payram_directories; load_configuration; reconfigure_container" ""
  expect_rc 0
  expect_container_env PAYRAM_API_LISTEN 0.0.0.0

  new_case api-listen-reconfigure-adds-nothing
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_setup "get_payram_directories; load_configuration; reconfigure_container" ""
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
}

# The carry rule, one for the script and the updater: PAYRAM_API_LISTEN=0.0.0.0
# only when the OLD image is below 3.14, the NEW one is 3.14 or newer (label,
# then tag), the old container published 8080, and the setting is empty.
test_api_listen_carry_rule_table() {
  new_case api-listen-old-unknown-version
  write_config main "$WEB_PORTS"
  add_container "payramapp/payram:main" "$WEB_PORTS"; add_image "payramapp/payram:main"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN

  new_case api-listen-old-below-new-latest-label-old
  write_config 3.12.0 "$WEB_PORTS"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"
  add_image "payramapp/payram:latest"; add_image_version "payramapp/payram:latest" 3.12.1
  run_update "1\n\n" latest
  expect_rc 0
  expect_no_container_env PAYRAM_API_LISTEN
}

# The bundled database accepts only a password login (scram) over TCP and
# `postgres` over the local socket (peer), so a dump needs
# `docker exec -u postgres payram pg_dump -d payram`. The hints say so
# everywhere; none still shows `pg_dump -U payram`, which asks for a password.
test_backup_hints_use_the_peer_login() {
  new_case backup-hints
  if grep -n "pg_dump -U" "$SETUP_SCRIPT" > "$CASE_DIR/old-hints"; then
    fail "an old pg_dump hint is left: $(head -1 "$CASE_DIR/old-hints" | cut -c1-120)"
  else
    pass
  fi
  # One owner for the command (a comment may quote it) and every hint goes through it.
  if [[ "$(grep -v '^[[:space:]]*#' "$SETUP_SCRIPT" | grep -c 'docker exec -u postgres payram pg_dump')" -eq 1 ]]; then pass; else fail "the pg_dump command is not written exactly once"; fi
  if [[ "$(grep -v '^[[:space:]]*#' "$SETUP_SCRIPT" | grep -c 'print_database_backup_hint ')" -ge 4 ]]; then pass; else fail "fewer than 4 hints use print_database_backup_hint"; fi
  if grep -q "payram/payram123" "$SETUP_SCRIPT"; then fail "the script still presents payram/payram123 as the database login"; else pass; fi

  # Bundled database: the peer-login dump, also in the form for a stopped container.
  run_setup 'DB_HOST=localhost; print_database_backup_hint backup.sql; print_database_backup_hint backup.sql stopped' ""
  expect_rc 0
  expect_output "docker exec -u postgres payram pg_dump -d payram > backup.sql"
  expect_output "docker start payram && docker exec -u postgres payram pg_dump -d payram > backup.sql && docker stop payram"

  # External database: there is no bundled server to exec into.
  run_setup 'DB_HOST=db.example.com; print_database_backup_hint backup.sql; print_database_backup_hint backup.sql stopped' ""
  expect_rc 0
  expect_output "external database (db.example.com): use your database host's own backup"
  expect_no_output "docker exec"
  expect_no_output "docker start"
}

# core uses the keys folder's db.password for the bundled database but falls back
# to POSTGRES_PASSWORD when that file cannot be made (root-fallback mode, macOS
# bind mounts), where the login keeps its first password: it is still passed,
# and only ever by name.
test_database_password_is_passed_by_name() {
  new_case database-password
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"
  run_update "1\n\n" 3.14.1
  expect_rc 0
  expect_called "^docker run .* -e POSTGRES_PASSWORD( |$)"
  expect_container_env POSTGRES_PASSWORD test-db-password
  expect_not_called "test-db-password"
}

# --- going back below v3.14 ---------------------------------------------------
# v3.14 re-seals stored values and changes the database login, so an older image
# cannot start on its data until core's prepare-rollback has undone that. The
# script runs `docker exec payram /payram prepare-rollback` itself, before
# anything is stopped, and goes on only when it exits 0.

# A running v3.14 container going to an older image: prepare-rollback runs after
# the older image is downloaded and before the container is stopped.
test_downgrade_prepares_the_rollback_first() {
  new_case downgrade-prepare
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_update "1\n\n" 3.12.0
  expect_rc 0
  expect_called '^docker exec payram /payram prepare-rollback$'
  expect_order '^docker pull payramapp/payram:3.12.0' '/payram prepare-rollback'
  expect_order '/payram prepare-rollback' '^docker stop'
  expect_not_called 'cancel-rollback'
  expect_container "$V312" running
  expect_no_output "payram prepare-rollback' first"
}

# Refused (exit 2, nothing changed): the update stops with core's reason, nothing
# is stopped or removed, and there is nothing to cancel.
test_downgrade_refused_by_prepare_rollback_changes_nothing() {
  new_case downgrade-refused
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_EXIT=2 FAKE_PREPARE_JSON='{"ok":false,"changed":false,"error":"2 payouts are still in flight"}' run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_output "2 payouts are still in flight"
  expect_not_called '^docker (stop|rm|run) '
  expect_not_called 'cancel-rollback'
  expect_container "$SECURITY_IMAGE" running
}

# A partial prepare (exit 3) leaves the rollback lock on a container that is
# still up, with some programs stopped: the lock is cancelled while it can still
# be reached, PayRam is restarted so every program starts again, the script waits
# for it to answer and says what happened. Nothing is stopped or replaced for the
# older version.
test_downgrade_partial_prepare_is_cancelled_and_restarted() {
  new_case downgrade-partial
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_EXIT=3 FAKE_PREPARE_JSON='{"ok":false,"changed":true,"error":"stopped 2 of 5 programs"}' run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_output "stopped 2 of 5 programs"
  expect_called '^docker exec payram /payram cancel-rollback$'
  expect_order '/payram prepare-rollback' '/payram cancel-rollback'
  expect_order '/payram cancel-rollback' '^docker restart payram'
  expect_not_called '^docker (stop|rm|run|start) '
  if [[ -e "$STATE/container/prepared" ]]; then fail "the rollback lock is still on the container"; else pass; fi
  expect_container "$SECURITY_IMAGE" running
  expect_output "PayRam is running again on the newer version"
  expect_no_output "if it does not, restart it"
}

# A prepared container that is stopped exits at once when started, and its
# cancel-rollback cannot run: it is replaced from the same image and spec (ports,
# settings), never `docker start`ed or restarted.
test_downgrade_partial_prepare_of_a_stopped_container_is_replaced() {
  new_case downgrade-partial-stopped
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_STOPS=1 FAKE_PREPARE_EXIT=3 FAKE_PREPARE_JSON='{"ok":false,"changed":true,"error":"failed after the commit"}' run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_not_called '^docker (start|restart) '
  expect_called '^docker rm '
  expect_called "^docker run .*payramapp/payram:3.14.0"
  expect_not_called "^docker run .*payramapp/payram:3.12.0"
  expect_container "$SECURITY_IMAGE" running
  expect_ports "$WEB_PORTS"
  if [[ -e "$STATE/container/prepared" ]]; then fail "the new container carries the rollback lock"; else pass; fi
  expect_output "replaced"
}

# A restart that fails after a successful cancel is followed by a replacement.
test_downgrade_failed_restart_after_cancel_is_replaced() {
  new_case downgrade-partial-restart-fails
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_RESTART_FAIL=1 FAKE_PREPARE_EXIT=3 run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_called '^docker restart payram'
  expect_called "^docker run .*payramapp/payram:3.14.0"
  expect_container "$SECURITY_IMAGE" running
}

# When cancel-rollback fails too and the container is up, the merchant gets the exact commands.
test_downgrade_failed_cancel_prints_the_commands() {
  new_case downgrade-cancel-fails
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_EXIT=3 FAKE_CANCEL_EXIT=1 run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_output "docker exec payram /payram cancel-rollback"
  expect_not_called '^docker (stop|rm|run|restart|start) '
}

# prepare-rollback that exits 3 (partly done) or 124 (killed by a timeout) with no
# parseable JSON line says nothing about what it changed: the exit status alone
# counts as "changed", so the lock is cancelled and PayRam restarted. The same
# garbage with an exit status that means "could not run" (1) cancels nothing.
test_downgrade_prepare_without_json_is_judged_by_its_exit_status() {
  local rc
  for rc in 3 124; do
    new_case "downgrade-no-json-exit-$rc"
    write_config 3.14.0 "$WEB_PORTS"
    add_key_file "$KEY" marker
    add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
    FAKE_PREPARE_EXIT=$rc FAKE_PREPARE_JSON='killed: no json here' run_update "1\n\n" 3.12.0
    expect_rc 1
    expect_called '^docker exec payram /payram cancel-rollback$'
    expect_order '/payram cancel-rollback' '^docker restart payram'
    expect_not_called '^docker (stop|rm|run|start) '
    expect_container "$SECURITY_IMAGE" running
    expect_output "no reason given"
  done

  new_case downgrade-no-json-exit-1
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_EXIT=1 FAKE_PREPARE_JSON='killed: no json here' run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_not_called 'cancel-rollback'
  expect_not_called '^docker (stop|rm|run|restart|start) '
}

# Where nothing can have changed (an exit status that means "could not run"),
# there is nothing to cancel.
test_downgrade_prepare_that_could_not_run_is_not_cancelled() {
  new_case downgrade-not-run
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_PREPARE_EXIT=1 FAKE_PREPARE_JSON='{"ok":false,"changed":false,"error":"the database cannot be opened"}' run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_output "the database cannot be opened"
  expect_not_called 'cancel-rollback'
  expect_not_called '^docker (stop|rm|run) '
}

# Core ends the payouts that were not sent when it goes from below v3.14 to v3.14 or
# newer: the merchant is told before confirming, and only then.
test_waiting_payouts_warning_only_when_crossing_the_security_release() {
  local name from to expected
  for name in "cross 3.13.0 3.14.0 yes" "cross-unknown 3.13.0 latest yes" "below 3.12.0 3.13.0 no" "above 3.14.0 3.14.1 no"; do
    read -r name from to expected <<< "$name"
    new_case "payout-warning-$name"
    write_config "$from" "$WEB_PORTS"
    add_key_file "$KEY" marker
    add_container "payramapp/payram:$from" "$WEB_PORTS"; add_image "payramapp/payram:$from"; add_image_version "payramapp/payram:$from" "$from"
    run_update "1\n\n" "$to"
    if [[ "$expected" == yes ]]; then
      expect_output "Payouts still waiting are not carried over"
    else
      expect_no_output "Payouts still waiting are not carried over"
    fi
  done
}

# No prepare-rollback unless a v3.14+ container is running and the target is
# known to be older: a stale marker on a running 3.12, a newer target, an
# unknown target and a stopped container all skip it.
test_prepare_rollback_only_for_a_running_security_release_going_below_it() {
  new_case prepare-skip-stale-marker
  write_config 3.12.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  run_update "1\n\n" 3.12.1
  expect_rc 0
  expect_not_called 'prepare-rollback'

  new_case prepare-skip-newer-target
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_update "1\n\n" 3.14.1
  expect_rc 0
  expect_not_called 'prepare-rollback'

  new_case prepare-skip-unknown-target
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_update "1\n\n" main
  expect_not_called 'prepare-rollback'

  new_case prepare-skip-stopped-container
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS" stopped; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  run_update "1\n\n" 3.12.0
  expect_not_called 'prepare-rollback'
  expect_output "is not running"
}

# An install tagged `latest` is judged by the label of the image it runs, read
# before the download moves the tag.
test_prepare_rollback_reads_the_running_image_label() {
  new_case prepare-latest-label
  write_config latest "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "payramapp/payram:latest" "$WEB_PORTS"; add_image "payramapp/payram:latest"
  add_image_version "payramapp/payram:latest" 3.14.0
  run_update "1\n\n" 3.12.0
  expect_rc 0
  expect_called '^docker exec payram /payram prepare-rollback$'
}

# After a successful prepare the old container carries the rollback lock, so it
# is never `docker start`ed again: when it cannot be removed the merchant is told
# how to finish, and when the older image does not start, how to put the newer one back.
test_downgrade_prepared_container_is_never_started_again() {
  new_case downgrade-rm-fails
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_RM_FAIL=1 run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_not_called '^docker start'
  expect_output "docker rm -f payram"

  new_case downgrade-start-fails
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_RUN_FAIL=1 run_update "1\n\n" 3.12.0
  expect_rc 1
  expect_not_called '^docker start'
  expect_output "--tag=3.14.0"

  # Without a prepare, the old behaviour stays: an unremovable container is started again.
  # (macOS: elsewhere a version update sets the old container aside instead.)
  new_case rm-fails-without-prepare
  write_config 3.12.0 "$WEB_PORTS"
  set_config OS_FAMILY macos
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  FAKE_RM_FAIL=1 run_update "1\n\n" 3.12.1
  expect_rc 1
  expect_called '^docker start payram'
}

# --- the updater after an update -------------------------------------------------
# An update installs the latest updater once PayRam runs the new version. An
# older updater keeps updating PayRam (v3.14 serves its backups too: owner,
# 2026-12-12), so a failed install is a warning with the command to run, on
# every target, and never undoes the update.
test_updater_install_after_an_update_never_fails_it() {
  new_case updater-after-update
  write_config 3.12.0 "$WEB_PORTS"
  add_key_file "$KEY"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_order '^docker run' '^updater install'
  expect_container "$SECURITY_IMAGE" running
  if [[ "$(grep -c '^updater install' "$STATE/calls")" == 1 ]]; then pass; else fail "the updater was not installed exactly once"; fi

  local how
  for how in FAKE_UPDATER_DOWNLOAD_FAIL FAKE_UPDATER_INSTALL_FAIL; do
    new_case "updater-after-update-$how"
    write_config 3.12.0 "$WEB_PORTS"
    add_key_file "$KEY"
    add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
    export "$how=1"
    run_update "1\n\n" 3.14.0
    unset "$how"
    expect_rc 0
    expect_container "$SECURITY_IMAGE" running
    expect_output "Dashboard updates keep working with the current one"
    expect_output "curl -fsSL https://raw.githubusercontent.com/PayRam/payram-updates/main/setup_payram_updater.sh | sudo bash"
    # The installer's own reason is shown, not thrown away.
    [[ "$how" == FAKE_UPDATER_INSTALL_FAIL ]] && expect_output "ERROR: the fake updater install failed"
  done

  # Same version: the restart happens, the failed install only warns.
  new_case updater-after-update-same-version
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"; add_image "$SECURITY_IMAGE"; add_image_version "$SECURITY_IMAGE" 3.14.0
  FAKE_UPDATER_INSTALL_FAIL=1 run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_called '^docker restart payram'
  expect_output "Dashboard updates keep working with the current one"
}

# A fresh install whose updater cannot be installed ends non-zero, with the
# command to install it, after PayRam itself is up.
test_fresh_install_fails_loudly_without_the_updater() {
  local main_body
  main_body="$(sed -n '/^main() {/,/^}/p' "$SETUP_SCRIPT")"
  if grep -q 'install_payram_updater || updater_installed=false' <<<"$main_body"; then pass; else fail "main does not record a failed updater install"; fi
  if grep -q 'PayRam Updater is not installed' <<<"$main_body" && grep -q 'exit 1' <<<"$main_body"; then pass; else fail "main does not end non-zero without the updater"; fi
  local fn
  fn="$(sed -n '/^install_payram_updater() {/,/^}/p' "$SETUP_SCRIPT")"
  if grep -q 'return 0' <<<"$fn"; then fail "install_payram_updater still reports success on a failure path"; else pass; fi
}

# --- the generated install key ----------------------------------------------------
# A new key must be exactly what `openssl rand -hex 32` gives (64 hex characters).
# Anything else (a broken or missing openssl) stops the install before a key file
# is written. persist_install_key also refuses a value that would not round-trip
# as one line; keys migrated from an older install keep any other format.

# run_in_case_home CODE KEYSTROKES: run_setup with the key folder inside the
# case's own home (load_configuration does the same), never the real one. $ORIGINAL_HOME is the case home.
run_in_case_home() { run_setup "PAYRAM_CORE_DIR=\"\$ORIGINAL_HOME/.payram-core\"; $1" "$2"; }

test_generated_key_is_64_hex() {
  new_case generated-key-ok
  run_in_case_home 'AES_KEY=""; generate_aes_key' "\n"
  expect_rc 0
  local key
  key="$(cat "$(keys_dir)/install.key" 2>/dev/null)"
  if [[ "$key" =~ ^[0-9a-f]{64}$ ]]; then pass; else fail "install.key is not 64 hex characters: ${#key} characters"; fi
  expect_key_file_mode 400

  local bad
  for bad in "short" "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF" "$KEY-extra" "$(printf '%s\n%s' "$KEY" more)"; do
    new_case generated-key-bad
    BAD_KEY="$bad" run_in_case_home 'AES_KEY=""; openssl() { printf "%s" "$BAD_KEY"; }; generate_aes_key' "\n"
    if [[ "$RC" != 0 ]]; then pass; else fail "generate_aes_key accepted '$bad'"; fi
    if [[ -e "$(keys_dir)/install.key" ]]; then fail "a key file was written for '$bad'"; else pass; fi
  done

  new_case generated-key-openssl-missing
  run_in_case_home 'AES_KEY=""; openssl() { return 127; }; generate_aes_key' "\n"
  if [[ "$RC" != 0 ]]; then pass; else fail "generate_aes_key went on without openssl"; fi
  if [[ -e "$(keys_dir)/install.key" ]]; then fail "a key file was written without openssl"; else pass; fi
}

test_persist_install_key_refuses_a_value_that_is_not_one_line() {
  new_case persist-bad-key
  run_in_case_home 'AES_KEY="$(printf "two\nlines")"; persist_install_key' ""
  if [[ "$RC" != 0 ]]; then pass; else fail "a two-line key was written"; fi
  run_in_case_home 'AES_KEY="has space"; persist_install_key' ""
  if [[ "$RC" != 0 ]]; then pass; else fail "a key with a space was written"; fi
  if [[ -e "$(keys_dir)/install.key" ]]; then fail "a key file exists"; else pass; fi
}

# --- backup and way back ---------------------------------------------------------
# A version update copies the stopped PayRam's data, sets the old container aside and
# keeps the new version only if it answers. Every other way out puts the version and
# the data that were there before back. Reported 2026-12-17: an install whose
# database could not be exported within the updater's limit had no way to update.

db_file() { printf '%s' "$HOME_DIR/.payram-core/db/postgres/payments"; }
backups() { ls -d "$HOME_DIR/.payram-backups"/*/ 2>/dev/null; }
expect_db() { if [[ "$(cat "$(db_file)")" == "$1" ]]; then pass; else fail "database is '$(cat "$(db_file)")', expected '$1'"; fi; }
expect_no_previous() { if [[ -d "$STATE/previous" ]]; then fail "payram-previous is left behind"; else pass; fi; }
# new_update_case NAME: PayRam 3.12.0 running, with data.
new_update_case() {
  new_case "$1"
  write_config 3.12.0 "$WEB_PORTS"
  add_container "$V312" "$WEB_PORTS"; add_image "$V312"; add_image_version "$V312" 3.12.0
  echo "my payments" > "$(db_file)"
  mkdir -p "$HOME_DIR/.payram-core/log"; echo "log line" > "$HOME_DIR/.payram-core/log/app.log"
}
# expect_back_on_312: the old version runs again with its data and settings.
expect_back_on_312() {
  expect_rc 1
  expect_container "$V312" running
  expect_db "my payments"
  expect_config IMAGE_TAG 3.12.0
  expect_ports "$WEB_PORTS"
  expect_image "$V312"
  expect_no_previous
  expect_output "PayRam is running again on the version it had before"
}

test_version_update_backs_up_then_updates() {
  new_update_case backup-then-update
  mkdir -p "$HOME_DIR/.payram-backups/20260101-000000" "$HOME_DIR/.payram-backups/my-own-folder"
  touch "$HOME_DIR/.payram-backups/20260101-000000/config.env"
  FAKE_RUN_WRITES="$(db_file)" run_setup "ASSUME_YES=true; update_payram_container" "" 3.14.0
  expect_rc 0
  expect_container payramapp/payram:3.14.0 running
  expect_order '^docker pull' '^docker stop -t 120 payram'
  expect_order '^docker stop' '^docker rename payram payram-previous'
  expect_order '^docker rename' '^docker run'
  expect_order '^docker run' '^docker rm payram-previous$'
  expect_not_called '^docker exec payram .*pg_dump'
  expect_no_previous
  local backup; backup="$(backups | grep -v -e 20260101 -e my-own-folder)"
  if [[ "$(cat "$backup/data/db/postgres/payments")" == "my payments" ]]; then pass; else fail "the backup lacks the database"; fi
  if [[ -s "$backup/data/keys/install.key" && -f "$backup/config.env" ]]; then pass; else fail "the backup lacks the key or config.env"; fi
  if [[ -e "$backup/data/log" ]]; then fail "the backup has the logs"; else pass; fi
  if [[ "$(file_mode "$backup")" == 700 ]]; then pass; else fail "the backup folder is readable by others"; fi
  if [[ -e "$HOME_DIR/.payram-backups/20260101-000000" ]]; then fail "the earlier backup is still there"; else pass; fi
  if [[ -d "$HOME_DIR/.payram-backups/my-own-folder" ]]; then pass; else fail "a folder this script did not make was removed"; fi
}

test_version_update_goes_back_when_the_new_version_never_answers() {
  new_update_case back-never-answers
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 FAKE_RUN_WRITES="$(db_file)" run_update "1\n\n" 3.14.0
  expect_back_on_312
  expect_output "failed-version.log"
  if grep -rq "changed by" "$HOME_DIR/.payram-backups"/*/data-of-failed-version; then pass; else fail "the failed version's data was not kept"; fi
  # The next try starts clean and works.
  run_update "1\n\n" 3.14.0
  expect_rc 0
  expect_container payramapp/payram:3.14.0 running
  expect_no_previous
}

test_version_update_goes_back_when_the_new_container_cannot_start() {
  new_update_case back-run-fails
  FAKE_RUN_FAIL=1 run_update "1\n\n" 3.14.0
  expect_back_on_312
}

# A database kept on another disk through a link: the backup holds the files, not the link.
test_version_update_backs_up_a_linked_database() {
  new_update_case backup-linked-database
  mv "$HOME_DIR/.payram-core/db" "$CASE_DIR/other-disk"; ln -s "$CASE_DIR/other-disk" "$HOME_DIR/.payram-core/db"
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 FAKE_RUN_WRITES="$(db_file)" run_update "1\\n\\n" 3.14.0
  expect_back_on_312
}

test_version_update_without_room_for_a_backup_changes_nothing() {
  new_update_case backup-no-room
  FAKE_DF_FREE_KB=1048576 run_setup 'check_disk_space_requirements() { :; }; check_disk_space_requirements_silent() { :; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 1
  expect_output "Not enough free space for a backup"
  expect_not_called '^docker stop'
  expect_container "$V312" running
  if [[ -n "$(backups)" ]]; then fail "an empty backup is left behind"; else pass; fi
}

test_version_update_goes_back_when_the_copy_fails() {
  new_update_case back-copy-fails
  echo secret > "$HOME_DIR/.payram-core/db/postgres/unreadable"; chmod 000 "$HOME_DIR/.payram-core/db/postgres/unreadable"
  run_update "1\n\n" 3.14.0
  expect_back_on_312
  expect_not_called '^docker rename'
  if [[ -n "$(backups)" ]]; then fail "half a backup is left behind"; else pass; fi
}

test_version_update_goes_back_when_interrupted() {
  local signal
  for signal in INT TERM HUP; do
    new_update_case "back-interrupted-$signal"
    run_setup "copy_data_folder() { kill -$signal \$\$; }; update_payram_container" "1\n\n" 3.14.0
    if [[ "$RC" != 0 ]]; then pass; else fail "exit status 0 after $signal"; fi
    expect_container "$V312" running
    expect_db "my payments"
    expect_no_previous
  done
}

test_version_update_exports_an_external_database() {
  new_update_case external-export
  set_config DB_HOST db.example.com
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 0
  expect_order '^docker exec payram sh -c .*pg_dump' '^docker stop'
  expect_container payramapp/payram:3.14.0 running
  if [[ "$(cat "$(backups)/database.dump")" == "the dump" ]]; then pass; else fail "no database.dump"; fi

  new_update_case external-export-fails
  set_config DB_HOST db.example.com
  FAKE_DUMP_FAIL=1 run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 1
  expect_not_called '^docker stop'
  expect_container "$V312" running
  expect_output "lock timeout"
  expect_output "--update --tag=3.14.0 --yes --database-backed-up"

  new_update_case external-own-backup
  set_config DB_HOST db.example.com
  FAKE_DUMP_FAIL=1 run_setup 'tcp_check() { :; }; DATABASE_BACKED_UP=true; update_payram_container' "1\n\n" 3.14.0
  expect_rc 0
  expect_not_called 'pg_dump'
  expect_container payramapp/payram:3.14.0 running
}

# Run by another user than the one who installed PayRam, the new container would be
# given an empty folder and start with an empty database.
test_version_update_refuses_a_folder_without_the_database() {
  new_update_case database-elsewhere
  rm -rf "$HOME_DIR/.payram-core/db"
  run_update "1\n\n" 3.14.0
  expect_rc 1
  expect_output "would start empty"
  expect_not_called '^docker stop'
  expect_container "$V312" running
}

# --- external database TLS ----------------------------------------------------

# external_case NAME MODE: a v3.14 install on an external database saved with MODE.
external_case() {
  new_case "$1"
  write_config 3.14.0 "$WEB_PORTS"
  set_config DB_HOST db.example.com
  set_config POSTGRES_SSLMODE "$2"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  printf 'POSTGRES_SSLMODE=%s\nPOSTGRES_HOST=db.example.com\n' "$2" > "$STATE/container/env"
  add_image "$SECURITY_IMAGE"
  # A stand-in psql (a server that takes every mode): no test reaches the network.
  fake_psql disable allow prefer require verify-ca verify-full
}

# An existing install keeps its saved mode (new options stay off for it), and an
# external database on a mode that can fall back to plain text is warned about
# with the one-line fix. The fix, run as printed, moves it to require.
test_external_database_keeps_its_mode_and_is_warned() {
  external_case tls-existing-prefer prefer
  run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE prefer
  expect_config POSTGRES_SSLMODE prefer
  expect_output "can be unencrypted (POSTGRES_SSLMODE=prefer)"
  expect_output "sudo env POSTGRES_SSLMODE=require bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'"
  expect_called "^docker restart payram"

  POSTGRES_SSLMODE=require run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE require
  expect_config POSTGRES_SSLMODE require
  expect_called "^docker run .* -e POSTGRES_SSLMODE( |$)"
  expect_no_output "can be unencrypted"

  # The next update, with nothing in the environment, keeps require.
  run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE require
  expect_no_output "can be unencrypted"

  for mode in disable allow; do
    external_case "tls-existing-$mode" "$mode"
    run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
    expect_rc 0
    expect_output "can be unencrypted (POSTGRES_SSLMODE=$mode)"
  done
}

# The bundled database is unchanged: prefer, no warning, and a mode that needs TLS
# (which it does not use) is refused before anything changes.
test_bundled_database_tls_is_unchanged() {
  new_case tls-bundled
  write_config 3.14.0 "$WEB_PORTS"
  add_key_file "$KEY" marker
  add_container "$SECURITY_IMAGE" "$WEB_PORTS"
  add_image "$SECURITY_IMAGE"
  run_update "2\n\n" 3.14.0
  expect_rc 0
  expect_no_output "can be unencrypted"
  expect_container_env POSTGRES_SSLMODE prefer
  POSTGRES_SSLMODE=verify-full run_update "2\n\n" 3.14.0
  expect_rc 1
  expect_output "the bundled database does not use"
  expect_not_called "^docker (stop|rm|run|restart)"
  expect_config POSTGRES_SSLMODE prefer
}

# Only the six libpq modes are accepted; config.env is sourced as root.
test_database_sslmode_value_is_checked() {
  external_case tls-bad-mode prefer
  for bad in 'required' 'require"; touch x; "' '$(id)'; do
    POSTGRES_SSLMODE="$bad" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
    expect_rc 1
    expect_output "POSTGRES_SSLMODE must be one of"
    expect_not_called "^docker (stop|rm|run|restart)"
    expect_config POSTGRES_SSLMODE prefer
  done
}

# fake_psql MODES...: a psql that connects only with these PGSSLMODE values (the
# server's behaviour) and records the TLS settings of every attempt.
fake_psql() {
  mkdir -p "$CASE_DIR/bin"
  printf '%s\n' "$@" > "$CASE_DIR/psql-accepts"
  : > "$CASE_DIR/psql-attempts"
  cat > "$CASE_DIR/bin/psql" <<EOF
#!/bin/bash
env | grep -E '^PGSSL' | sort > "$CASE_DIR/psql-env"
echo "\${PGSSLMODE:-}" >> "$CASE_DIR/psql-attempts"
grep -qx -- "\${PGSSLMODE:-}" "$CASE_DIR/psql-accepts" && exit 0
# A server that takes prefer but not require has no TLS: say it as libpq does.
case "\${PGSSLMODE:-}" in require|verify-*)
  if grep -qx prefer "$CASE_DIR/psql-accepts" && ! grep -qx require "$CASE_DIR/psql-accepts"; then
    echo 'psql: error: connection to server at "db.example.com", port 5432 failed: server does not support SSL, but SSL was required' >&2
  fi ;;
esac
echo 'psql: error: connection to server failed: FATAL:  password authentication failed for user "payram"' >&2
exit 2
EOF
  chmod +x "$CASE_DIR/bin/psql"
}
expect_psql_env() {
  local actual
  actual="$(tr '\n' ' ' < "$CASE_DIR/psql-env" 2>/dev/null | sed 's/ *$//')"
  if [[ "$actual" == "$1" ]]; then pass; else fail "psql ran with '$actual', expected '$1'"; fi
}
expect_psql_attempts() {
  local actual
  actual="$(tr '\n' ' ' < "$CASE_DIR/psql-attempts" 2>/dev/null | sed 's/ *$//')"
  if [[ "$actual" == "$1" ]]; then pass; else fail "psql tried '$actual', expected '$1'"; fi
}
# new_ca FILE: a self-signed CA certificate.
new_ca() {
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$CASE_DIR/ca.key" -out "$1" -days 2 -subj "/CN=test database CA" >/dev/null 2>&1
}
# data_folder_ca: the CA certificate in the data folder, as the operator puts it.
data_folder_ca() {
  mkdir -p "$HOME_DIR/.payram-core/tls"
  new_ca "$HOME_DIR/.payram-core/tls/db-ca.crt"
}
EXTERNAL_LOGIN="db.example.com\n5432\npayram\npayram\nsecret\n"
run_external_setup() {  # KEYSTROKES (after the login)
  PATH="$CASE_DIR/bin:$PATH" run_setup 'get_payram_directories; configure_external_database; echo "MODE=$POSTGRES_SSLMODE"' "$EXTERNAL_LOGIN${1:-}"
}

# A new external database is not asked about TLS: the installer connects with the
# strongest mode that works. Without a CA file: require (encrypted), and prefer
# only when the server offers no TLS, with a warning and the fix.
test_new_external_database_chooses_tls_without_asking() {
  new_case tls-auto-require
  fake_psql require prefer
  run_external_setup
  expect_rc 0
  expect_output "MODE=require"
  expect_psql_attempts "require"
  expect_psql_env "PGSSLMODE=require"
  expect_output "Encrypted, never plain text (require)"
  expect_no_output "Select option"

  new_case tls-auto-no-tls-server
  fake_psql prefer disable
  run_external_setup
  expect_rc 0
  expect_output "MODE=prefer"
  expect_psql_attempts "require prefer"
  expect_output "does not offer TLS"

  # Wrong login: no mode connects, the operator is told and asked to retry (n).
  new_case tls-auto-wrong-login
  fake_psql
  run_external_setup "n\n"
  expect_rc 1
  expect_output "Database connection failed"
  expect_output "PostgreSQL said: psql: error: connection to server failed: FATAL:  password authentication failed"
  expect_psql_attempts "require"
}

# With the provider's CA certificate in the data folder: verify-full; require
# (chain checked against the file) when the certificate's name differs from the
# host; an error, never plain text, when the file does not match the server; and
# an error for a file that is not a usable certificate.
test_new_external_database_verifies_with_the_ca_file() {
  local ca
  new_case tls-auto-verify-full
  data_folder_ca
  ca="$HOME_DIR/.payram-core/tls/db-ca.crt"
  fake_psql verify-full require prefer
  run_external_setup
  expect_rc 0
  expect_output "MODE=verify-full"
  expect_psql_attempts "verify-full"
  expect_psql_env "PGSSLMODE=verify-full PGSSLROOTCERT=$ca"
  expect_output "certificate and name are verified"

  # Signed by the CA but issued to another name: verify-ca, which still fails
  # closed if the file goes later (require would not).
  new_case tls-auto-name-mismatch
  data_folder_ca
  fake_psql verify-ca require prefer
  run_external_setup
  expect_rc 0
  expect_output "MODE=verify-ca"
  expect_psql_attempts "verify-full verify-ca"
  expect_output "not issued to db.example.com"

  # The server accepts require, but only without the (wrong) CA file: the fake
  # psql refuses any attempt that names it, as libpq does.
  new_case tls-auto-wrong-ca
  data_folder_ca
  fake_psql require
  sed -i.bak 's|^grep -qx|[[ -z "${PGSSLROOTCERT:-}" ]] \&\& grep -qx|' "$CASE_DIR/bin/psql"
  run_external_setup "n\n"
  expect_rc 1
  expect_output "does not match your database's certificate"
  expect_psql_attempts "verify-full verify-ca require"
  expect_psql_env "PGSSLMODE=require"

  new_case tls-auto-junk-ca
  mkdir -p "$HOME_DIR/.payram-core/tls"
  echo "not a certificate" > "$HOME_DIR/.payram-core/tls/db-ca.crt"
  fake_psql require prefer
  run_external_setup "n\n"
  expect_rc 1
  expect_output "is not a usable CA certificate"
  expect_psql_attempts ""

  new_case tls-auto-linked-ca
  mkdir -p "$HOME_DIR/.payram-core/tls" "$CASE_DIR/elsewhere"
  new_ca "$CASE_DIR/elsewhere/ca.pem"
  ln -s "$CASE_DIR/elsewhere/ca.pem" "$HOME_DIR/.payram-core/tls/db-ca.crt"
  fake_psql verify-full require prefer
  run_external_setup "n\n"
  expect_rc 1
  expect_output "is not a usable CA certificate"
}

# POSTGRES_SSLMODE given to the run (advanced) is used as given and never
# weakened: if the server refuses it, the setup stops instead of stepping down.
test_new_external_database_explicit_mode_is_never_weakened() {
  new_case tls-explicit-verify-full
  fake_psql verify-full require prefer
  POSTGRES_SSLMODE=verify-full run_external_setup
  expect_rc 0
  expect_output "MODE=verify-full"
  if grep -q -E '^PGSSLROOTCERT=/etc/(ssl|pki)/' "$CASE_DIR/psql-env"; then pass; else fail "no system CA bundle for verify-full: $(cat "$CASE_DIR/psql-env")"; fi

  new_case tls-explicit-require-no-tls-server
  fake_psql prefer
  POSTGRES_SSLMODE=require run_external_setup "n\n"
  expect_rc 1
  expect_psql_attempts "require"
  expect_output "You set POSTGRES_SSLMODE=require"

  new_case tls-explicit-disable
  fake_psql disable
  POSTGRES_SSLMODE=disable run_external_setup
  expect_rc 0
  expect_output "MODE=disable"
  expect_output "can be unencrypted"
}

# Every updater since v0.2.3 runs pg_dump with the environment of
# /etc/payram/updater.env, so one marked PGSSLROOTCERT line there lets an
# updater of any version check the database the way PayRam does. The line
# follows the install; an operator's own line is never touched.
test_updater_env_follows_the_database_ca() {
  local envf ca
  new_case tls-updater-env
  envf="$CASE_DIR/updater.env"
  printf 'UPDATER_PORT=2567\nPOLICY_URL=https://example.test/policy.json\n' > "$envf"
  chmod 600 "$envf"
  data_folder_ca
  ca="$HOME_DIR/.payram-core/tls/db-ca.crt"
  local sync='get_payram_directories; restart_updater_for_env() { echo RESTARTED; }; DB_HOST=db.example.com; sync_updater_database_ca'
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=require run_setup "$sync" ""
  expect_rc 0
  if grep -qx "PGSSLROOTCERT=\"$ca\"" "$envf"; then pass; else fail "no CA line in updater.env: $(cat "$envf")"; fi
  if grep -qx "UPDATER_PORT=2567" "$envf"; then pass; else fail "updater.env lost a setting"; fi
  if [[ "$(file_mode "$envf")" == 600 ]]; then pass; else fail "updater.env is not 0600"; fi
  expect_output "RESTARTED"

  # Nothing changed: no rewrite, no restart.
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=require run_setup "$sync" ""
  expect_no_output "RESTARTED"
  if [[ "$(grep -c '^PGSSLROOTCERT=' "$envf")" == 1 ]]; then pass; else fail "the line was added twice"; fi

  # The CA file removed, require: the line goes.
  rm -f "$ca"
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=require run_setup "$sync" ""
  if grep -q '^PGSSLROOTCERT=' "$envf"; then fail "the line stayed without a CA file"; else pass; fi
  if grep -qF "kept in step by setup_payram.sh" "$envf"; then fail "the marker stayed"; else pass; fi
  expect_output "RESTARTED"

  # verify-full without a file: the system bundle.
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=verify-full run_setup "$sync" ""
  if grep -q -E '^PGSSLROOTCERT="/etc/(ssl|pki)/' "$envf"; then pass; else fail "no system bundle line: $(cat "$envf")"; fi

  # A container with a CA setting of its own: no line, or it would win over that file.
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=verify-full run_setup "PGSSLROOTCERT=/root/payram/rds.pem; $sync" ""
  if grep -q '^PGSSLROOTCERT=' "$envf"; then fail "the line hides the container's own CA: $(cat "$envf")"; else pass; fi
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=verify-full run_setup "$sync" ""

  # The bundled database: no line.
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=prefer run_setup 'get_payram_directories; restart_updater_for_env() { echo RESTARTED; }; DB_HOST=localhost; sync_updater_database_ca' ""
  if grep -q '^PGSSLROOTCERT=' "$envf"; then fail "a bundled install got a CA line"; else pass; fi

  # An operator's own line is left alone.
  printf 'PGSSLROOTCERT=/opt/my-ca.pem\n' >> "$envf"
  data_folder_ca
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=require run_setup "$sync" ""
  if [[ "$(grep '^PGSSLROOTCERT=' "$envf")" == "PGSSLROOTCERT=/opt/my-ca.pem" ]]; then pass; else fail "the operator's line was changed: $(cat "$envf")"; fi
  expect_output "sets its own PGSSLROOTCERT"
  expect_no_output "RESTARTED"

  # No updater installed (no env file): nothing is created.
  rm -f "$envf"
  UPDATER_ENV_FILE="$envf" POSTGRES_SSLMODE=require run_setup "$sync" ""
  if [[ -e "$envf" ]]; then fail "an env file was created"; else pass; fi
}

# The update's own backup of an external database runs pg_dump in the container
# with the TLS settings payram-core uses.
test_external_database_export_uses_the_ca_file() {
  new_update_case tls-export
  set_config DB_HOST db.example.com
  set_config POSTGRES_SSLMODE verify-full
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 0
  expect_called '^docker exec payram sh -c ca="\$\{PAYRAM_DATA_DIR:-/root/payram\}/tls/db-ca.crt"; case "\$\{POSTGRES_SSLMODE:-prefer\}" in require\|verify-\*\) .*export PGSSLROOTCERT="\$ca"; .*verify-\*\) export PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt .*pg_dump'
}

# A config.env with no POSTGRES_SSLMODE line and no container to read it from
# keeps prefer, what the installer always passed: never disable by omission.
test_missing_saved_sslmode_keeps_prefer() {
  new_case tls-no-saved-mode
  write_config 3.14.0 "$WEB_PORTS"
  sed -i.bak '/^POSTGRES_SSLMODE=/d' "$HOME_DIR/.payraminfo/config.env"
  set_config DB_HOST db.example.com
  add_key_file "$KEY" marker
  add_image "$SECURITY_IMAGE"
  # No container: the readiness check asks to continue (y), then keep 3.14.0.
  run_setup 'tcp_check() { :; }; update_payram_container' "y\n2\n\n" 3.14.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE prefer
  expect_config POSTGRES_SSLMODE prefer
}

# An installer update of an external install with a CA file brings the updater's
# env file in step, whether or not the newest updater could be installed.
test_update_brings_the_updater_env_in_step() {
  local envf
  for outcome in installed failed; do
    external_case "tls-update-updater-env-$outcome" require
    envf="$CASE_DIR/updater.env"
    printf 'UPDATER_PORT=2567\n' > "$envf"
    data_folder_ca
    local stub='install_payram_updater() { return 0; }'
    [[ "$outcome" == failed ]] && stub='install_payram_updater() { return 1; }'
    UPDATER_ENV_FILE="$envf" run_setup "tcp_check() { :; }; restart_updater_for_env() { echo RESTARTED; }; $stub; update_payram_container" "2\n\n" 3.14.0
    expect_rc 0
    if grep -qx "PGSSLROOTCERT=\"$HOME_DIR/.payram-core/tls/db-ca.crt\"" "$envf"; then pass; else fail "updater.env not in step: $(cat "$envf")"; fi
    expect_output "RESTARTED"
  done
}

# An update never leaves PayRam unable to reach its database: new TLS settings
# (a mode from the fix command, a CA file put in later) are tried from the host
# first, and the update stops before anything changes when they fail where the
# current settings work. With no TLS change, nothing is tried (as before).
test_update_checks_new_tls_settings_first() {
  external_case tls-preflight-no-change prefer
  fake_psql
  PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_psql_attempts ""

  external_case tls-preflight-ok prefer
  fake_psql require prefer
  POSTGRES_SSLMODE=require PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_psql_attempts "require"
  expect_container_env POSTGRES_SSLMODE require

  external_case tls-preflight-server-without-tls prefer
  fake_psql prefer
  POSTGRES_SSLMODE=require PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 1
  expect_output "turn on TLS (SSL) at the database first. Nothing was changed."
  expect_not_called "^docker (stop|rm|run|restart)"
  expect_container_env POSTGRES_SSLMODE prefer
  expect_config POSTGRES_SSLMODE prefer

  external_case tls-preflight-wrong-ca require
  data_folder_ca
  fake_psql require
  sed -i.bak 's|^grep -qx|[[ -z "${PGSSLROOTCERT:-}" ]] \&\& grep -qx|' "$CASE_DIR/bin/psql"
  PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 1
  expect_output "refuses POSTGRES_SSLMODE=require with the CA certificate"
  expect_not_called "^docker (stop|rm|run|restart)"

  external_case tls-preflight-junk-ca require
  mkdir -p "$HOME_DIR/.payram-core/tls"; echo junk > "$HOME_DIR/.payram-core/tls/db-ca.crt"
  fake_psql require
  PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 1
  expect_output "is not a usable CA certificate"
  expect_not_called "^docker (stop|rm|run|restart)"

  # This host cannot reach the database at all: it cannot judge, so the update goes on.
  external_case tls-preflight-unreachable prefer
  fake_psql
  POSTGRES_SSLMODE=require PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_output "Could not reach your database to check its TLS settings"
  expect_container_env POSTGRES_SSLMODE require
}

# A require that fails for another reason (a login error, a dropped connection)
# is reported, never taken as "the server has no TLS": no step down to prefer.
test_new_external_database_only_steps_down_when_the_server_has_no_tls() {
  new_case tls-auto-flaky
  fake_psql prefer require
  # The first require attempt fails (as a network blip would), then any works.
  sed -i.bak 's|^grep -qx -- |[[ -f "'"$CASE_DIR"'/blip-done" ]] \&\& grep -qx -- |; s|^# A server that takes|touch "'"$CASE_DIR"'/blip-done"\n# A server that takes|' "$CASE_DIR/bin/psql"
  run_external_setup "y\n$EXTERNAL_LOGIN"
  expect_rc 0
  expect_output "MODE=require"
  expect_psql_attempts "require require"
  expect_no_output "does not offer TLS"
}

# prefer, allow and disable never name the CA file (PayRam does not verify then,
# and libpq would verify against it and fall back to plain text on a mismatch).
test_plaintext_modes_never_use_the_ca_file() {
  new_case tls-prefer-no-ca
  data_folder_ca
  fake_psql prefer
  POSTGRES_SSLMODE=prefer run_external_setup
  expect_rc 0
  expect_psql_env "PGSSLMODE=prefer"
}

# An update never weakens the running container's encryption unasked: a
# config.env that says prefer while PayRam runs require keeps require.
test_update_never_weakens_tls_unasked() {
  external_case tls-no-weakening prefer
  printf 'POSTGRES_SSLMODE=require\nPOSTGRES_HOST=db.example.com\n' > "$STATE/container/env"
  PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_output "keeping require"
  expect_container_env POSTGRES_SSLMODE require
  expect_not_called "^docker (rm|run)"
  # Asked for on this run, it is done.
  POSTGRES_SSLMODE=prefer PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE prefer
}

# --unattended asks nothing: built-in database, or the one in POSTGRES_*.
test_new_install_without_questions() {
  local answers='is_port_free() { :; }; uname() { echo Linux; }; UNATTENDED=true; get_payram_directories; configure_database; configure_ssl; configure_port_mapping; generate_aes_key; echo "chose $DB_HOST/$DB_NAME ${POSTGRES_SSLMODE:-} ports $PRIMARY_PORT_MAPPING"'
  new_case unattended-built-in
  run_setup "$answers" ""
  expect_rc 0
  expect_output "chose localhost/payram prefer ports 80:80"

  new_case unattended-external
  fake_psql require
  POSTGRES_HOST=db.example.com POSTGRES_DATABASE=shop POSTGRES_USERNAME=u POSTGRES_PASSWORD=pw run_setup "$answers" ""
  expect_rc 0
  expect_output "chose db.example.com/shop require ports 80:80"

  new_case unattended-external-incomplete
  POSTGRES_HOST=db.example.com run_setup "$answers" ""
  expect_rc 1
  expect_output "POSTGRES_DATABASE must be set too"
}

# config.env is read as shell code by every run: whatever a value holds comes
# back as it was, and is never executed.
test_config_keeps_every_character() {
  local value='a"b$c`touch '"$WORK_DIR"'/ran`d\e$(touch '"$WORK_DIR"'/ran)'"'"'f $%k'
  new_case config-characters
  VALUE="$value" run_setup 'get_payram_directories; DB_PASSWORD="$VALUE"; AES_KEY="$VALUE"; OS_FAMILY=debian; OS_DISTRO=ubuntu; save_configuration; DB_PASSWORD=""; AES_KEY=""; load_configuration; [[ "$DB_PASSWORD" == "$VALUE" && "$AES_KEY" == "$VALUE" ]] && echo "every character kept"' ""
  expect_rc 0
  expect_output "every character kept"
  if [[ -e "$WORK_DIR/ran" ]]; then fail "a value in config.env was executed"; else pass; fi
}

# An install that stopped before PayRam first ran is not an installation; its
# key is used again. Neither is a CA certificate copied there first.
test_an_unfinished_install_can_be_run_again() {
  local ask='check_existing_installation; UNATTENDED=true; generate_aes_key; echo "key $AES_KEY"'
  new_case unfinished-install
  mkdir -p "$HOME_DIR/.payram-core/keys" "$HOME_DIR/.payram-core/tls"; rmdir "$HOME_DIR/.payraminfo"
  printf 'first-key' > "$HOME_DIR/.payram-core/keys/install.key"
  run_setup "$ask" ""
  expect_rc 0
  expect_output "key first-key"

  new_case finished-install
  rmdir "$HOME_DIR/.payraminfo"; mkdir -p "$HOME_DIR/.payram-core/db"
  run_setup "$ask" ""
  expect_output "EXISTING PAYRAM INSTALLATION"
  expect_no_output "key first-key"
}

# A certificate added to an install that started without one: HTTPS is published.
test_adding_a_certificate_publishes_443() {
  local add='get_payram_directories; load_configuration; SSL_CERT_PATH=/etc/letsencrypt/live/x; reconfigure_container'
  new_update_case ssl-added-later
  set_config RETAINED_PORTS "80:80"; : > "$STATE/container/ports"; echo 80:80 > "$STATE/container/ports"
  run_setup "is_port_free() { :; }; $add" ""
  expect_rc 0
  expect_ports "80:80 443:443"
  expect_config RETAINED_PORTS "80:80 443:443"

  new_update_case ssl-443-in-use
  set_config RETAINED_PORTS "80:80"; echo 80:80 > "$STATE/container/ports"
  run_setup "is_port_free() { return 1; }; $add" ""
  expect_rc 0
  expect_ports "80:80"
  expect_output "Port 443 is in use"
}

# The data folder is on a disk of its own: nothing of it moves to the backup's disk.
test_way_back_with_the_data_on_another_disk() {
  new_update_case back-other-disk
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 FAKE_RUN_WRITES="$(db_file)" run_setup 'disk_of() { case "$1" in *.payram-backups*) echo a ;; *) echo b ;; esac; }; HEALTH_WAIT_MINUTES=1; update_payram_container' "1\n\n" 3.14.0
  expect_back_on_312
  expect_db "my payments"
  if grep -rq "changed by" "$HOME_DIR/.payram-backups"/*/data-of-failed-version; then pass; else fail "what the failed version wrote was not kept"; fi
  if [[ -d "$HOME_DIR/.payram-backups/$(basename "$(ls -d "$HOME_DIR/.payram-backups"/*/ | tail -1)")/data/db/postgres" ]]; then pass; else fail "the backup was moved, not copied"; fi

  # The database folder is a link to that disk.
  new_update_case back-linked-disk
  mv "$HOME_DIR/.payram-core/db/postgres" "$CASE_DIR/disk"; ln -s "$CASE_DIR/disk" "$HOME_DIR/.payram-core/db/postgres"
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 FAKE_RUN_WRITES="$(db_file)" run_setup 'disk_of() { case "$1" in *.payram-backups*) echo a ;; *) echo b ;; esac; }; HEALTH_WAIT_MINUTES=1; update_payram_container' "1\n\n" 3.14.0
  expect_back_on_312
  expect_db "my payments"
  if grep -rq "changed by" "$HOME_DIR/.payram-backups"/*/data-of-failed-version; then pass; else fail "what the failed version wrote was not kept"; fi

  # No room for what the failed version wrote: that goes, the data comes back.
  new_update_case back-other-disk-full
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 FAKE_RUN_WRITES="$(db_file)" run_setup 'disk_of() { case "$1" in *.payram-backups*) echo a ;; *) echo b ;; esac; }; HEALTH_WAIT_MINUTES=1; docker() { if [[ "$1" == run ]]; then export FAKE_DF_FREE_KB=10; fi; command docker "$@"; }; update_payram_container' "1\n\n" 3.14.0
  expect_back_on_312
  expect_db "my payments"
}

# HTTPS is configured but its certificate files are gone: PayRam serves HTTP, and
# a version that works is not taken for one that failed.
test_update_counts_http_when_the_certificate_is_gone() {
  new_update_case https-files-gone
  set_config SSL_CERT_PATH /etc/letsencrypt/live/gone.example.com; set_config SSL_MODE custom
  run_setup 'docker() { if [[ "$*" == *https://localhost* ]]; then return 1; fi; command docker "$@"; }; HEALTH_WAIT_MINUTES=1; update_payram_container' "1\n\n" 3.14.0
  expect_rc 0
  expect_container payramapp/payram:3.14.0 running
}

# An update never makes a new install key: the data needs the one it has.
test_update_takes_the_install_key_from_the_container_or_stops() {
  local key_file
  new_update_case key-in-container-only; key_file="$HOME_DIR/$KEYS_REL/install.key"
  set_config AES_KEY ""; rm -f "$key_file"; echo "AES_KEY=the-running-key" > "$STATE/container/env"
  run_update "1\n\n" 3.14.0
  expect_rc 0
  if [[ "$(cat "$key_file")" == the-running-key ]]; then pass; else fail "install.key is not the running key"; fi

  new_update_case key-nowhere; key_file="$HOME_DIR/$KEYS_REL/install.key"
  set_config AES_KEY ""; rm -f "$key_file"; : > "$STATE/container/env"
  run_update "1\n\n" 3.14.0
  expect_rc 1
  expect_output "install key was not found"
  expect_not_called '^docker (stop|rm|run|rename)'
  if [[ -e "$key_file" ]]; then fail "a new key was made"; else pass; fi
}

# config.env has another database password than PayRam runs with.
test_update_tries_a_saved_password_that_differs() {
  external_case saved-password-wrong require
  echo "POSTGRES_PASSWORD=the-real-one" >> "$STATE/container/env"; fake_psql none
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.1
  expect_rc 1
  expect_output "the saved one does not work"
  expect_not_called '^docker (stop|rm|run|rename)'

  external_case saved-host-wrong require
  printf 'POSTGRES_HOST=other.example.com\nPOSTGRES_PASSWORD=test-db-password\n' > "$STATE/container/env"; fake_psql none
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.1
  expect_rc 1
  expect_output "the saved one does not work"

  external_case saved-password-changed require
  echo "POSTGRES_PASSWORD=the-old-one" >> "$STATE/container/env"
  add_image payramapp/payram:3.14.1; add_image_version payramapp/payram:3.14.1 3.14.1
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.1
  expect_rc 0
}

# A new install with a private CA on a version that does not read the file yet.
test_new_install_with_a_ca_file_before_3_15() {
  new_case new-install-ca-3.14
  add_image payramapp/payram:3.14.0; add_image_version payramapp/payram:3.14.0 3.14.0
  data_folder_ca
  run_setup 'IMAGE_TAG=3.14.0; DB_HOST=db.example.com; DB_PORT=5432; DB_NAME=n; DB_USER=u; DB_PASSWORD=p; get_payram_directories; POSTGRES_SSLMODE=verify-full; check_database_with_new_image new-install; echo "MODE=$POSTGRES_SSLMODE"' ""
  expect_output "MODE=require"
  expect_output "does not check its certificate"
}

# A colon or a backslash in the password reaches psql as it is.
test_database_password_with_colon_and_backslash() {
  new_case pgpass; fake_psql prefer
  printf '#!/bin/bash\ncat "$PGPASSFILE" > "%s"\n' "$CASE_DIR/pgpass" > "$CASE_DIR/bin/psql"
  run_setup 'get_payram_directories; POSTGRES_SSLMODE=prefer; DB_HOST=h; DB_PORT=5432; DB_NAME=n; DB_USER=u; DB_PASSWORD="a:b\\c"; test_postgres_connection' ""
  expect_rc 0
  if [[ "$(cat "$CASE_DIR/pgpass")" == 'h:5432:n:u:a\:b\\c' ]]; then pass; else fail "pgpass: $(cat "$CASE_DIR/pgpass")"; fi
}

# The data from before an update could not be put back: PayRam stays stopped
# rather than run the old version on the new version's database.
test_undo_never_starts_on_half_restored_data() {
  new_update_case undo-move-fails
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 run_setup 'mv() { case "$*" in */data/db*) return 1 ;; esac; command mv "$@"; }; HEALTH_WAIT_MINUTES=1; update_payram_container' "1\n\n" 3.14.0
  expect_rc 1
  expect_output "could not be put back"
  expect_not_called '^docker start payram$'
  run_update "y\n1\n\n" 3.14.0
  expect_rc 1
  expect_not_called '^docker run'
}

# Nor does the HTTPS menu start PayRam on it.
test_https_menu_refuses_half_restored_data() {
  new_update_case ssl-half-restored
  echo /somewhere > "$HOME_DIR/.payraminfo/.putting-data-back"
  run_setup 'get_payram_directories; load_configuration; reconfigure_container' ""
  expect_rc 1
  expect_not_called '^docker (stop|rm|run|start)'
}

# Reset shows what it deletes and does nothing without the word.
test_reset_asks_first() {
  new_update_case reset-no
  run_setup 'reset_payram_environment || true' "no\nno\n"
  expect_output "permanently delete ALL PayRam data"
  expect_output ".payram-backups"
  expect_no_output "unbound variable"
  expect_not_called '^docker (stop|rm)'
  expect_db "my payments"
}

# No cron is a warning, never the end of an install.
test_new_install_goes_on_without_cron() {
  new_case install-no-cron; certificate_tools
  NO_CRON=1 run_setup "$CERT"' OS_FAMILY=debian; install_certbot() { :; }; generate_letsencrypt_cert() { :; }; configure_ssl_letsencrypt; echo "went on with $SSL_CERT_PATH"' "pay.example.com\na@example.com\ny\n"
  expect_rc 0
  expect_output "NOT renewed by itself"
  expect_output "went on with /etc/letsencrypt/live/pay.example.com"
}

# The updater and this script never change PayRam at the same time.
test_update_and_updater_never_overlap() {
  command -v flock >/dev/null 2>&1 || return 0   # macOS: no updater service there
  local setup='UPDATER_ENV_FILE="$2/updater.env"; tcp_check() { :; };'
  new_update_case updater-busy
  mkdir "$CASE_DIR/state"; echo "STATE_DIR=$CASE_DIR/state" > "$CASE_DIR/updater.env"
  (flock 9; sleep 20) 9>>"$CASE_DIR/state/container.lock" &
  local holder=$!; sleep 1
  run_setup "${setup//\$2/$CASE_DIR}"' update_payram_container' "1\n\n" 3.14.0
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  expect_rc 1
  expect_output "still being updated. Nothing was changed"
  expect_not_called '^docker (stop|rm|run)'

  new_update_case updater-idle
  mkdir "$CASE_DIR/state"; echo "STATE_DIR=$CASE_DIR/state" > "$CASE_DIR/updater.env"
  run_setup "${setup//\$2/$CASE_DIR}"' docker() { if [[ "$1" == stop ]]; then if flock -n '"$CASE_DIR"'/state/container.lock true; then echo "NOT HELD" >&2; else echo "held at the stop" >&2; fi; fi; command docker "$@"; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 0
  expect_output "held at the stop"
  expect_no_output "NOT HELD"
  if flock -n "$CASE_DIR/state/container.lock" true; then pass; else fail "the lock is still held"; fi
}

# The new version cannot even be started: back at once, not after ten minutes.
test_update_goes_back_at_once_when_the_start_fails() {
  new_update_case start-refused
  FAKE_RUN_FAIL=1 run_setup 'sleep() { [[ "$1" != 5 ]] || echo waited; }; update_payram_container' "1\n\n" 3.14.0
  expect_rc 1
  expect_output "could not be started"
  expect_container "$V312" running
  expect_db "my payments"
}

# The way back of an earlier update stopped half way: never start on what is
# there, empty or without its key, whatever is missing.
test_no_start_while_data_is_being_put_back() {
  new_update_case way-back-cut-off
  FAKE_UNHEALTHY=payramapp/payram:3.14.0 run_setup 'mv() { case "$*" in */data/keys*) kill -KILL $$ ;; esac; command mv "$@"; }; HEALTH_WAIT_MINUTES=1; update_payram_container' "1\n\n" 3.14.0 2>/dev/null
  if [[ -f "$HOME_DIR/.payraminfo/.putting-data-back" ]]; then pass; else fail "no marker while the data was moved"; fi
  run_update "y\n1\n\n" 3.14.0
  expect_rc 1
  expect_output "stopped while it was putting PayRam's data back"
  expect_not_called '^docker run'
  if [[ -e "$HOME_DIR/.payram-core/keys/install.key" ]]; then fail "a new install key was made"; else pass; fi
}

# A first install whose container did not start goes on with --update, unasked.
test_a_first_install_that_did_not_start_goes_on() {
  new_case first-start-refused
  FAKE_RUN_FAIL=1 run_setup 'OS_FAMILY=debian; OS_DISTRO=ubuntu; get_payram_directories; UNATTENDED=true; configure_internal_database; PRIMARY_PORT_MAPPING=80:80; IMAGE_TAG=3.14.0; deploy_payram_container' ""
  expect_rc 1
  run_setup 'UNATTENDED=true; ASSUME_YES=true; docker rm -f payram; update_payram_container' "" 3.14.0
  expect_rc 0
  expect_container payramapp/payram:3.14.0 running
}

# --- the certificate's renewal (with real certbot and PayRam: tests/https) ---

# certificate_tools: the real script in this case's folder, with a stand-in
# certbot that runs the hooks only when $DUE is set and fails when $FAILS is.
certificate_tools() {
  cat > "$CASE_DIR/bin/certbot" <<'EOF'
#!/bin/bash
echo "certbot $*" >> "$FAKE_DOCKER_STATE/calls"
while [[ $# -gt 0 ]]; do case "$1" in --pre-hook) pre="$2"; shift ;; --post-hook) post="$2"; shift ;; esac; shift; done
[[ -n "${DUE:-}" ]] || exit 0
$pre; echo "port 80 free: $([[ -f "$FAKE_DOCKER_STATE/container/running" ]] && echo no || echo yes)" >> "$FAKE_DOCKER_STATE/calls"
$post; [[ -z "${FAILS:-}" ]]
EOF
  chmod +x "$CASE_DIR/bin/certbot"
  CERT='CERTIFICATE_SCRIPT="$2/payram-certificate"; CERTIFICATE_JOB="$2/job"; CERTIFICATE_JOB_ALPINE="$2/no-alpine"; CERTIFICATE_STOPPED="$2/payram-certificate.stopped"; ensure_cron() { [[ -z "${NO_CRON:-}" ]]; }; cron_runs() { ensure_cron; };
    certificate_script_real="$(certificate_script)"; certificate_script() { printf "%s\n" "${certificate_script_real//\/var\/lib/$2}"; };'
  CERT="${CERT//\$2/$CASE_DIR}"
}

test_renewal_pauses_payram_only_when_due() {
  new_update_case renew-due; certificate_tools
  DUE=1 run_setup "$CERT"' setup_certbot_renewal pay.example.com; "$CERTIFICATE_SCRIPT" renew pay.example.com' ""
  expect_rc 0
  expect_called 'port 80 free: yes'
  expect_order '^docker stop' '^docker start payram'
  expect_container "$V312" running
  if grep -q "root $CASE_DIR/payram-certificate renew pay.example.com$" "$CASE_DIR/job"; then pass; else fail "no daily job"; fi

  new_update_case renew-not-due; certificate_tools
  run_setup "$CERT"' setup_certbot_renewal pay.example.com; "$CERTIFICATE_SCRIPT" renew pay.example.com' ""
  expect_rc 0
  expect_not_called '^docker (stop|start)'

  new_update_case renew-fails; certificate_tools
  DUE=1 FAILS=1 run_setup "$CERT"' setup_certbot_renewal pay.example.com; "$CERTIFICATE_SCRIPT" renew pay.example.com' ""
  if [[ "$RC" != 0 ]]; then pass; else fail "a failed renewal ends with 0"; fi
  expect_container "$V312" running
}

# An update stops PayRam to copy its data: a renewal then must not start it.
test_renewal_never_starts_payram_it_did_not_stop() {
  new_update_case renew-during-update; certificate_tools
  DUE=1 run_setup "$CERT"' setup_certbot_renewal pay.example.com; docker stop payram; "$CERTIFICATE_SCRIPT" renew pay.example.com' ""
  expect_rc 0
  expect_not_called '^docker start'

  new_update_case renew-after-power-loss; certificate_tools
  run_setup "$CERT"' setup_certbot_renewal pay.example.com; "$CERTIFICATE_SCRIPT" stop; "$CERTIFICATE_SCRIPT" renew pay.example.com' ""
  expect_rc 0
  expect_container "$V312" running
}

# Which certificates --update repairs: those this installer made. $1 of the
# case: SSL_MODE; $2: how certbot's record says it was made (- for no record).
test_update_repairs_only_our_own_certificates() {
  # Reads the case's own record instead of /etc/letsencrypt/renewal, with the real patterns.
  local repair='get_payram_directories; load_configuration;
    grep() { local a=(); for x; do a+=("${x/\/etc\/letsencrypt\/renewal/$RECORDS}"); done; command grep "${a[@]}"; };
    openssl() { [[ "$*" != *checkend* || -z "${ENDS_SOON:-}" ]]; }; repair_certificate_renewal'
  record() { mkdir -p "$CASE_DIR/records"; export RECORDS="$CASE_DIR/records"; [[ "$1" == - ]] || printf '[renewalparams]\nauthenticator = %s\n%s\n' "$1" "${2:-}" > "$RECORDS/pay.example.com.conf"; }
  local mode record expected
  while read -r mode record expected; do
    new_update_case "repair-$mode-$record"; certificate_tools
    set_config SSL_CERT_PATH /etc/letsencrypt/live/pay.example.com
    [[ "$mode" == old ]] || set_config SSL_MODE "$mode"   # before 2026 the mode was not saved
    record "$record"; run_setup "$CERT $repair" ""
    expect_rc 0
    if [[ "$expected" == repaired ]]; then expect_config SSL_MODE letsencrypt; expect_called 'certbot renew --cert-name pay.example.com .*--dry-run'
    else expect_not_called '^certbot'; if [[ -e "$CASE_DIR/job" ]]; then fail "a job was made"; else pass; fi; fi
  done <<'EOF'
letsencrypt standalone repaired
old standalone repaired
custom standalone untouched
letsencrypt webroot untouched
old - untouched
EOF
  new_update_case repair-twice; certificate_tools
  set_config SSL_CERT_PATH /etc/letsencrypt/live/pay.example.com
  record standalone; run_setup "$CERT $repair; repair_certificate_renewal" ""
  if [[ "$(grep -c '^certbot' "$STATE/calls")" == 1 ]]; then pass; else fail "tested more than once"; fi

  # Cannot be renewed: the update still succeeds, and says so.
  new_update_case repair-fails; certificate_tools
  set_config SSL_CERT_PATH /etc/letsencrypt/live/pay.example.com
  record standalone; DUE=1 FAILS=1 ENDS_SOON=1 run_setup "$CERT $repair" ""
  expect_rc 0
  expect_output "could not be renewed"
  expect_container "$V312" running
}

test_update_says_when_nobody_renews_the_certificate() {
  local repair='get_payram_directories; load_configuration;
    grep() { local a=(); for x; do a+=("${x/\/etc\/letsencrypt\/renewal/$RECORDS}"); done; command grep "${a[@]}"; };
    openssl() { :; }; repair_certificate_renewal'
  new_update_case repair-other-hooks; certificate_tools
  set_config SSL_CERT_PATH /etc/letsencrypt/live/pay.example.com; set_config SSL_MODE letsencrypt
  mkdir "$CASE_DIR/records"; printf 'authenticator = standalone\npost_hook = systemctl reload postfix\n' > "$CASE_DIR/records/pay.example.com.conf"
  RECORDS="$CASE_DIR/records" run_setup "$CERT $repair" ""
  expect_rc 0
  expect_output "not one this installer can renew"
  expect_not_called '^certbot'

  new_update_case repair-no-cron; certificate_tools
  set_config SSL_CERT_PATH /etc/letsencrypt/live/pay.example.com
  mkdir "$CASE_DIR/records"; printf 'authenticator = standalone\n' > "$CASE_DIR/records/pay.example.com.conf"
  NO_CRON=1 RECORDS="$CASE_DIR/records" run_setup "$CERT $repair" ""
  expect_rc 0
  expect_output "NOT renewed by itself"
  expect_no_output "renews by itself"
}

# A renewal and an update at the same time: the update waits for the renewal, and
# a renewal that comes during the update does not touch PayRam.
test_update_and_renewal_never_overlap() {
  new_update_case update-waits; certificate_tools
  run_setup "$CERT"' install_certificate_script; "$CERTIFICATE_SCRIPT" stop; waited=0
    sleep() { waited=$((waited + 1)); if [[ "$waited" == 3 ]]; then "$CERTIFICATE_SCRIPT" start; fi; }
    stop_payram 120; "$CERTIFICATE_SCRIPT" start; echo "waited $waited"' ""
  expect_rc 0
  expect_output "waited 3"
  if [[ -f "$STATE/container/running" ]]; then fail "PayRam runs while the update has it stopped"; else pass; fi

  # The renewal asked just before the update stopped PayRam.
  new_update_case renewal-loses-the-race; certificate_tools
  run_setup "$CERT"' install_certificate_script; docker() { command docker "$@"; if [[ "$1" == stop ]]; then : > "$CERTIFICATE_STOPPED"; fi; }; stop_payram 120; "$CERTIFICATE_SCRIPT" start' ""
  expect_rc 0
  if [[ -f "$STATE/container/running" ]]; then fail "the renewal started PayRam during the update"; else pass; fi

  new_update_case renewal-during-check; certificate_tools
  mkdir -p "$STATE/previous"; date -u +%Y-%m-%dT%H:%M:%SZ > "$STATE/previous/finished"
  run_setup "$CERT"' install_certificate_script; "$CERTIFICATE_SCRIPT" stop' ""
  expect_rc 1
  expect_not_called '^docker stop'

  # Left behind by a power loss long ago: renewals go on. (Needs GNU date.)
  if date -u -d 2026-01-01T00:00:00Z +%s >/dev/null 2>&1; then
    new_update_case renewal-old-leftover; certificate_tools
    mkdir -p "$STATE/previous"; echo 2026-01-01T00:00:00.123456789Z > "$STATE/previous/finished"
    run_setup "$CERT"' install_certificate_script; "$CERTIFICATE_SCRIPT" stop' ""
    expect_rc 0
    expect_called '^docker stop'
  fi

  # A renewal that began while PayRam was stopped has port 80 for a moment.
  new_update_case update-waits-for-port-80; certificate_tools
  run_setup "$CERT"' RETAINED_PORTS="80:80"; n=0; is_port_free() { n=$((n + 1)); (( n > 3 )); }; wait_for_port_80; echo "asked $n times"' ""
  expect_output "asked 4 times"
}

# Which droplets --update converts. The conversion itself: tests/droplet.
test_only_an_older_droplet_is_converted() {
  local ask='DROPLET_UNIT="$3/payram.service"; PAYRAM_INFO_DIR="$3/.payraminfo"; if is_older_droplet; then echo older; else echo normal; fi'
  new_case droplet-older
  printf 'ExecStart=/usr/bin/docker run --rm \\\n  --name payram-mainnet \\\n' > "$HOME_DIR/payram.service"
  run_setup "$ask" ""; expect_output older
  # Moved by hand, its container gone for a moment (an update that was cut off).
  touch "$HOME_DIR/.payraminfo/config.env"
  run_setup "$ask" ""; expect_output normal
  add_container payramapp/payram:3.14.0 "80:80"
  run_setup "$ask" ""; expect_output normal
  touch "$HOME_DIR/.payraminfo/.droplet-conversion"
  run_setup "$ask" ""; expect_output older
  rm "$HOME_DIR/payram.service"
  run_setup "$ask" ""; expect_output normal
}

# A new install asks once whether releases may install by themselves, Enter
# means yes, and nobody who cannot answer is switched on.
test_auto_update_question() {
  local ask='uname() { echo Linux; }; OS_FAMILY=debian; ask_auto_update; echo "AUTO_UPDATE=$AUTO_UPDATE"'
  local answer want
  while IFS='|' read -r answer want; do
    new_case "auto-update-ask-${answer//[^a-z]/_}-$want"
    run_setup "$ask" "$answer"
    expect_rc 0
    expect_output "AUTO_UPDATE=$want"
  done <<'ANSWERS'
\n|yes
y\n|yes
YES\n|yes
n\n|no
No\n|no
maybe\nn\n|no
|no
ANSWERS
  new_case auto-update-unattended
  run_setup "UNATTENDED=true; ASSUME_YES=true; $ask" ""; expect_output "AUTO_UPDATE=no"
  new_case auto-update-unattended-yes
  PAYRAM_AUTO_UPDATE=yes run_setup "UNATTENDED=true; $ask" ""; expect_output "AUTO_UPDATE=yes"
  new_case auto-update-assume-yes
  run_setup "ASSUME_YES=true; $ask" ""; expect_output "AUTO_UPDATE=yes"
  new_case auto-update-variable-no
  PAYRAM_AUTO_UPDATE=No run_setup "ASSUME_YES=true; $ask" ""; expect_output "AUTO_UPDATE=no"
  new_case auto-update-variable-typo
  PAYRAM_AUTO_UPDATE=never run_setup "ASSUME_YES=true; $ask" ""; expect_output "AUTO_UPDATE=no"
  new_case auto-update-macos
  run_setup 'OS_FAMILY=macos; ask_auto_update; echo "AUTO_UPDATE=$AUTO_UPDATE"' ""; expect_output "AUTO_UPDATE=no"
}

# The answer reaches the updater; one that is older, or not running, is a note
# and never a failed install.
test_auto_update_is_turned_on() {
  new_case auto-update-on
  printf '#!/bin/bash\necho "$*" > "%s/updater-args"\n' "$CASE_DIR" > "$CASE_DIR/bin/payram-updater"; chmod +x "$CASE_DIR/bin/payram-updater"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=yes; apply_auto_update' ""
  expect_rc 0
  expect_output "Automatic updates are on"
  if [[ "$(cat "$CASE_DIR/updater-args")" == "auto-update on" ]]; then pass; else fail "the updater was asked: $(cat "$CASE_DIR/updater-args")"; fi
  rm "$CASE_DIR/updater-args"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=no; apply_auto_update' ""
  expect_rc 0
  if [[ "$(cat "$CASE_DIR/updater-args")" == "auto-update off" ]]; then pass; else fail "after a no the updater was asked: $(cat "$CASE_DIR/updater-args")"; fi

  # The updater says what it is worth: "on" alone would be a false promise.
  new_case auto-update-untrusted
  printf '#!/bin/bash\nprintf "Automatic updates: on\\nStatus:            untrusted_policy\\n"\n' > "$CASE_DIR/bin/payram-updater"; chmod +x "$CASE_DIR/bin/payram-updater"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=yes; apply_auto_update' ""
  expect_rc 0
  expect_output "nothing installs by itself yet"
  expect_no_output "✅ Automatic updates are on"

  new_case auto-update-no-is-not-lost
  printf '#!/bin/bash\n[ "$2" = off ] && exit 1\necho "Automatic updates: on"\n' > "$CASE_DIR/bin/payram-updater"; chmod +x "$CASE_DIR/bin/payram-updater"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=no; apply_auto_update' ""
  expect_rc 0
  expect_output "still on from an earlier install"

  new_case auto-update-older-updater
  printf '#!/bin/bash\necho "Unknown command: $1" >&2; exit 1\n' > "$CASE_DIR/bin/payram-updater"; chmod +x "$CASE_DIR/bin/payram-updater"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=yes; apply_auto_update' ""
  expect_rc 0
  expect_output "sudo payram-updater auto-update on"
  UPDATER_BIN="$CASE_DIR/bin/payram-updater" run_setup 'AUTO_UPDATE=no; apply_auto_update' ""
  expect_rc 0
}

# An update of an existing install never asks and never changes the setting.
test_update_never_touches_auto_update() {
  local body
  body="$(sed -n '/^update_payram_container() {/,/^}/p; /^install_updater_or_warn() {/,/^}/p' "$SETUP_SCRIPT")"
  if grep -q 'auto_update' <<<"$body"; then fail "the update path touches automatic updates"; else pass; fi
}

# PayRam's own client has the last word on the database, before the working
# container is touched: psql takes certificates PayRam refuses.
test_update_asks_payrams_own_database_client() {
  local new_image="payramapp/payram:3.15.0"
  external_case tls-own-client-refuses verify-full
  data_folder_ca
  add_image "$new_image"; add_image_version "$new_image" 3.15.0
  FAKE_DATABASE_ACCEPTS="require" run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.15.0
  expect_rc 1
  expect_output "PayRam 3.15.0 cannot connect to your database: failed to connect to \`user=payram database=payram\`: db.example.com:5432: tls error: x509: certificate relies on legacy Common Name"
  expect_output "Nothing was changed: PayRam keeps running as it was."
  expect_not_called "^docker (stop|rm|rename|restart)"
  expect_container_env POSTGRES_SSLMODE verify-full
  expect_called "^docker run --rm --name payram-database-check --user payram "

  external_case tls-own-client-accepts verify-full
  data_folder_ca
  add_image "$new_image"; add_image_version "$new_image" 3.15.0
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.15.0
  expect_rc 0
  expect_container_env POSTGRES_SSLMODE verify-full

  # An older image has no such command, and does not read the CA file.
  external_case tls-own-client-older-image require
  run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 0
  expect_not_called "check-database"
}

# What psql verified with tls/db-ca.crt, a version before 3.15 would refuse.
test_older_version_refuses_the_ca_file() {
  local check='IMAGE_TAG=3.14.0; DB_HOST=db.example.com; DB_PORT=5432; DB_NAME=n; DB_USER=u; DB_PASSWORD=p; get_payram_directories; check_database_with_new_image && rc=0 || rc=$?; echo "RC=$rc"' mode
  for mode in verify-full verify-ca require; do
    new_case "tls-older-image-$mode"
    add_image payramapp/payram:3.14.0; add_image_version payramapp/payram:3.14.0 3.14.0
    data_folder_ca
    run_setup "POSTGRES_SSLMODE=$mode; $check" ""
    if [[ "$mode" == require ]]; then expect_output "RC=0"; else expect_output "RC=1"; expect_output "needs PayRam 3.15.0 or later"; fi
  done
  # A publicly trusted certificate: the file is there for 3.15 and not needed now.
  new_case tls-older-image-public-ca
  add_image payramapp/payram:3.14.0; add_image_version payramapp/payram:3.14.0 3.14.0
  data_folder_ca; fake_psql verify-full
  run_setup "POSTGRES_SSLMODE=verify-full; $check" ""
  expect_output "RC=0"
}

# PayRam's own user must be able to read the CA file; root always can, so no
# connection test made as root shows it.
test_update_refuses_a_ca_file_payram_cannot_read() {
  local part
  for part in file folder; do
    external_case "tls-ca-private-$part" verify-full
    data_folder_ca
    if [[ "$part" == file ]]; then chmod 600 "$HOME_DIR/.payram-core/tls/db-ca.crt"; else chmod 700 "$HOME_DIR/.payram-core/tls"; fi
    run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
    expect_rc 1
    expect_output "sudo chmod 755 $HOME_DIR/.payram-core/tls && sudo chmod 644 $HOME_DIR/.payram-core/tls/db-ca.crt"
    expect_not_called "^docker (stop|rm|rename|restart)"
  done
}

# A new install that chose verify-full with psql steps down to verify-ca when the
# certificate does not name the server the way PayRam needs; a mode that was
# asked for is never changed.
test_new_install_steps_down_to_what_payram_accepts() {
  local check='IMAGE_TAG=3.15.0; DB_HOST=db.example.com; DB_PORT=5432; DB_NAME=payram; DB_USER=payram; DB_PASSWORD=secret; POSTGRES_SSLMODE=verify-full; check_database_with_new_image new-install && rc=0 || rc=$?; echo "RC=$rc MODE=$POSTGRES_SSLMODE"'
  new_case tls-new-cn-only
  add_image payramapp/payram:3.15.0; add_image_version payramapp/payram:3.15.0 3.15.0
  FAKE_DATABASE_ACCEPTS="verify-ca require" run_setup "$check" ""
  expect_output "RC=0 MODE=verify-ca"
  expect_output "checks the certificate, not the name"
  new_case tls-new-asked-for
  add_image payramapp/payram:3.15.0; add_image_version payramapp/payram:3.15.0 3.15.0
  FAKE_DATABASE_ACCEPTS="verify-ca require" run_setup "INVOKED_POSTGRES_SSLMODE=verify-full; $check" ""
  expect_output "RC=1 MODE=verify-full"
}

# A container made by hand can name its own CA file; it is kept, and the
# server's own PGSSLROOTCERT is never taken for it.
test_containers_own_ca_setting_is_kept() {
  external_case tls-own-pgsslrootcert verify-full
  printf 'PGSSLROOTCERT=/root/payram/rds.pem\n' >> "$STATE/container/env"
  touch "$HOME_DIR/.payram-core/rds.pem"
  add_image payramapp/payram:3.15.0; add_image_version payramapp/payram:3.15.0 3.15.0
  PGSSLROOTCERT=/etc/ssl/host.pem run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.15.0
  expect_rc 0
  expect_container_env PGSSLROOTCERT /root/payram/rds.pem
  expect_config PGSSLROOTCERT /root/payram/rds.pem
  if grep -q 'PGSSLROOTCERT=/root/payram/rds.pem' "$STATE/database-check-env"; then pass; else fail "the check ran with: $(cat "$STATE/database-check-env")"; fi
}

# Its CA file in a folder the new container does not get: stop before it is lost.
test_containers_ca_file_in_another_folder_is_refused() {
  external_case tls-own-ca-mount verify-full
  printf 'PGSSLROOTCERT=/certs/rds.pem\n' >> "$STATE/container/env"
  run_setup 'tcp_check() { :; }; update_payram_container' "1\n\n" 3.14.1
  expect_rc 1
  expect_output "which the new one would not have. Nothing was changed"
  expect_not_called "^docker (stop|rm|run|restart)"
}

# A container without POSTGRES_SSLMODE runs on prefer: asking for require is a
# change, and is tried first.
test_new_mode_is_tried_when_the_container_has_none() {
  external_case tls-preflight-container-without-mode prefer
  printf 'POSTGRES_HOST=db.example.com\n' > "$STATE/container/env"
  fake_psql prefer
  POSTGRES_SSLMODE=require PATH="$CASE_DIR/bin:$PATH" run_setup 'tcp_check() { :; }; update_payram_container' "2\n\n" 3.14.0
  expect_rc 1
  expect_output "turn on TLS (SSL) at the database first. Nothing was changed."
  expect_not_called "^docker (stop|rm|run|restart)"
}

# The SSL wizard recreates the container too: never with a weaker connection, nor
# with one PayRam cannot use. Its steps stop PayRam, so this comes before them.
test_ssl_wizard_checks_the_database_first() {
  local wizard='uname() { echo Linux; }; detect_system_info() { :; }; reconfigure_container() { echo "RECREATED WITH $POSTGRES_SSLMODE"; }; configure_ssl_update_remove() { reconfigure_container; }; configure_ssl_update'
  external_case tls-wizard-keeps-mode require
  set_config POSTGRES_SSLMODE prefer
  run_setup "$wizard" "3\n"
  expect_output "RECREATED WITH require"

  external_case tls-wizard-refused verify-full
  data_folder_ca
  printf 'payramapp/payram:3.15.0' > "$STATE/container/image"
  add_image payramapp/payram:3.15.0; add_image_version payramapp/payram:3.15.0 3.15.0
  FAKE_DATABASE_ACCEPTS="require" run_setup "$wizard" "3\n"
  expect_rc 1
  expect_output "cannot connect to your database"
  expect_no_output "RECREATED"
}

# --- the setup key: only the installer can create the first account -------------
SETUP_KEY_PATTERN='pr_setup_[A-Za-z0-9_-]{43}'
SAVED_SETUP_KEY="pr_setup_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
ON_A_TERMINAL='output_is_a_terminal() { true; };'
HAS_PUBLIC_IP='get_public_ip() { echo 203.0.113.7; };'
setup_key_file() { printf '%s' "$HOME_DIR/.payraminfo/setup-key"; }
sha256_of() { printf '%s' "$1" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1; }
expect_no_setup_key_file() { if [[ -e "$(setup_key_file)" ]]; then fail "a setup key is saved"; else pass; fi; }

# run_install "STUBS" ARGS: main itself, on an empty server, without a person.
run_install() {
  rm -rf "$HOME_DIR/.payraminfo" "$HOME_DIR/.payram-core"
  run_setup "check_privileges() { :; }; detect_system_info() { OS_FAMILY=debian; OS_DISTRO=ubuntu; }; install_all_dependencies() { :; }; is_port_free() { :; }; init_logging() { :; }; $1 main $2" ""
}
# new_locked_case NAME: PayRam 3.14.0 with a setup key and no account yet.
new_locked_case() {
  new_case "$1"
  write_config 3.14.0 "80:80"
  set_config PAYRAM_SETUP_KEY_HASH "$(sha256_of "$SAVED_SETUP_KEY")"
  add_container "$SECURITY_IMAGE" "80:80"; add_image "$SECURITY_IMAGE"
  add_container_env "PAYRAM_SETUP_KEY_HASH=$(sha256_of "$SAVED_SETUP_KEY")"
  printf '%s\n' "$SAVED_SETUP_KEY" > "$(setup_key_file)"
}
# The key KEY is only where it may be: not in a log, a command line, the
# container or config.env.
expect_setup_key_kept_secret() {
  local place
  for place in "$CASE_DIR/setup.log" "$STATE/calls" "$STATE/container/env" "$STATE/lastrun" "$HOME_DIR/.payraminfo/config.env"; do
    if grep -q -F -- "$1" "$place" 2>/dev/null; then fail "the setup key is in $place"; else pass; fi
  done
}

# s5-23. A new server is locked before PayRam first starts, and the run ends
# with the link that opens it.
test_new_install_locks_the_first_sign_up() {
  local key
  new_case setup-key-new-install
  run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.14.0"
  expect_rc 0
  key="$(cat "$(setup_key_file)" 2>/dev/null)"
  if [[ "$key" =~ ^$SETUP_KEY_PATTERN$ ]]; then pass; else fail "no setup key was made ('$key')"; key=none; fi
  if [[ "$(file_mode "$(setup_key_file)")" == 600 ]]; then pass; else fail "setup-key is not mode 600"; fi
  expect_container_env PAYRAM_SETUP_KEY_HASH "$(sha256_of "$key")"
  expect_config PAYRAM_SETUP_KEY_HASH "$(sha256_of "$key")"
  expect_output "http://203.0.113.7/signup#setup=$key"
  if tail -6 "$CASE_DIR/out" | grep -q -F -- "$key"; then pass; else fail "the link is not at the end"; fi
  expect_output "--show-setup-key"
  expect_setup_key_kept_secret "$key"
}

# Output that goes to a file or a program (first boot, cloud-init, a pipe) can be
# a log: it says how to get the link, never the key.
test_new_install_keeps_the_key_out_of_captured_output() {
  local key
  new_case setup-key-captured
  run_install "" "--mainnet --unattended --tag=3.14.0"
  expect_rc 0
  key="$(cat "$(setup_key_file)" 2>/dev/null)"; key="${key:-none}"
  expect_no_output "$key"
  expect_no_output "#setup="
  expect_output "Your sign-up link is ready"
  expect_output "--show-setup-key"
  expect_setup_key_kept_secret "$key"
  run_setup "show_setup_key" ""
  expect_rc 0
  expect_output "http://YOUR-SERVER-IP/signup#setup=$key"
  expect_output "In place of YOUR-SERVER-IP"
}

# An image older than 3.14.0 does not know the key, so anyone who opens the
# sign-up page can create the first account: the run ends by saying so.
test_older_image_gets_no_setup_key() {
  new_case setup-key-old-image
  run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.13.0"
  expect_rc 0
  expect_container payramapp/payram:3.13.0 running
  expect_no_container_env PAYRAM_SETUP_KEY_HASH
  expect_no_setup_key_file
  expect_no_output "#setup="
  if tail -3 "$CASE_DIR/out" | grep -q -F -- "anyone who opens the sign-up page can. Create yours now: http://203.0.113.7/signup"; then pass; else fail "the run does not end by saying that sign-up is open"; fi

  # Also when nobody watches, and when PayRam does not answer in time.
  new_case setup-key-old-image-captured
  run_install "" "--mainnet --unattended --tag=3.13.0"
  expect_rc 0
  expect_output "anyone who opens the sign-up page can"
  new_case setup-key-old-image-starting
  FAKE_UNHEALTHY=payramapp/payram:3.13.0 run_install "$HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.13.0"
  expect_rc 0
  expect_output "PayRam does not answer yet"
  expect_output "anyone who opens the sign-up page can"
  expect_output "http://203.0.113.7/signup"
  expect_no_output "--show-setup-key"

  # The database already has its first account: nothing to claim, nothing to say.
  new_case setup-key-old-image-owned
  touch "$STATE/owner"
  run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.13.0"
  expect_rc 0
  expect_no_output "sign-up"
}

# A version that cannot be told is asked: when it has no lock, no link with a
# key is printed and the person hears that sign-up is open.
test_image_of_unknown_version_is_asked() {
  new_case setup-key-unknown-old
  FAKE_NO_SETUP_KEY=1 run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=sha-a676359"
  expect_rc 0
  expect_no_output "#setup="
  expect_output "anyone who opens the sign-up page can. Create yours now: http://203.0.113.7/signup"

  new_case setup-key-unknown-new
  run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=sha-a676359"
  expect_rc 0
  expect_output "/signup#setup=pr_setup_"
}

# A new install on a database that already has its first account: no link.
test_new_install_on_an_owned_database_prints_no_link() {
  new_case setup-key-owned-database
  touch "$STATE/owner"
  run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.14.0"
  expect_rc 0
  expect_no_setup_key_file
  expect_no_output "#setup="
  expect_output "already has its first account"
}

# Someone who keeps the key elsewhere passes only its hash.
test_new_install_takes_a_hash_made_elsewhere() {
  local own; own="$(sha256_of my-own-key)"
  new_case setup-key-own-hash
  PAYRAM_SETUP_KEY_HASH="$own" run_install "$ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.14.0"
  expect_rc 0
  expect_container_env PAYRAM_SETUP_KEY_HASH "$own"
  expect_no_setup_key_file
  expect_output "If you made the key yourself, open http://203.0.113.7/signup#setup="

  new_case setup-key-bad-hash
  PAYRAM_SETUP_KEY_HASH="$SAVED_SETUP_KEY" run_install "" "--mainnet --unattended --tag=3.14.0"
  expect_rc 1
  expect_output "It is never the key itself"
  expect_no_output "$SAVED_SETUP_KEY"
  expect_not_called "^docker run"
}

# No secure random bytes: the install stops before PayRam starts.
test_no_setup_key_without_openssl() {
  new_case setup-key-no-random
  run_install "generate_aes_key() { AES_KEY=$KEY; persist_install_key; }; openssl() { echo short; };" "--mainnet --unattended --tag=3.14.0"
  expect_rc 1
  expect_output "Could not make a setup key"
  expect_not_called "^docker run"
}

# openssl makes the key but not its hash: PayRam without a hash is open to
# anyone, so nothing is started and nothing of a new install is left.
test_no_start_without_the_setup_keys_hash() {
  local real_openssl bad
  real_openssl="$(command -v openssl)"
  for bad in 'return 1' 'echo "(stdin)= "' 'echo "SHA2-256(stdin)= abc123"'; do
    new_case "setup-key-no-hash-$(printf '%s' "$bad" | cksum | cut -d' ' -f1)"
    run_install "openssl() { if [[ \"\$1\" == dgst ]]; then $bad; else '$real_openssl' \"\$@\"; fi; }; $ON_A_TERMINAL $HAS_PUBLIC_IP" "--mainnet --unattended --tag=3.14.0"
    expect_rc 1
    expect_output "Could not make the setup key's SHA-256"
    expect_output "openssl dgst -sha256"
    expect_not_called "^docker run -d"
    expect_no_setup_key_file
    if [[ -e "$HOME_DIR/.payraminfo/config.env" || -e "$HOME_DIR/.payram-core/db" ]]; then fail "a half-made install is left"; else pass; fi
    # The next run is a new install again, not an existing one.
    run_setup "check_privileges() { :; }; check_existing_installation" ""
    expect_output "No existing PayRam installation detected"
  done

  new_locked_case setup-key-new-no-hash
  run_setup "openssl() { if [[ \"\$1\" == dgst ]]; then return 1; else '$real_openssl' \"\$@\"; fi; }; $HAS_PUBLIC_IP new_setup_key || exit 1" ""
  expect_rc 1
  expect_output "Could not make the setup key's SHA-256"
  expect_not_called "^docker (stop|rm|run|rename)"
  expect_config PAYRAM_SETUP_KEY_HASH "$(sha256_of "$SAVED_SETUP_KEY")"
  if [[ "$(cat "$(setup_key_file)")" == "$SAVED_SETUP_KEY" ]]; then pass; else fail "the saved setup key was replaced"; fi
}

# A first start that failed is finished by --update, still locked.
test_update_finishes_a_failed_first_start_locked() {
  local key
  new_case setup-key-failed-start
  FAKE_RUN_FAIL=1 run_install "" "--mainnet --unattended --tag=3.14.0"
  expect_rc 1
  key="$(cat "$(setup_key_file)" 2>/dev/null)"
  run_setup "check_privileges() { :; }; init_logging() { :; }; $ON_A_TERMINAL $HAS_PUBLIC_IP main --update --unattended --tag=3.14.0" ""
  expect_rc 0
  expect_container "$SECURITY_IMAGE" running
  expect_container_env PAYRAM_SETUP_KEY_HASH "$(sha256_of "$key")"
  expect_output "/signup#setup=${key:-none}"
}

# An update keeps the lock, and says nothing on an install that has none.
test_update_keeps_the_lock_and_adds_none() {
  local update="check_privileges() { :; }; init_logging() { :; }; $ON_A_TERMINAL $HAS_PUBLIC_IP main --update --yes --tag=3.14.1"
  new_locked_case setup-key-update-locked
  run_setup "$update" ""
  expect_rc 0
  expect_container payramapp/payram:3.14.1 running
  expect_container_env PAYRAM_SETUP_KEY_HASH "$(sha256_of "$SAVED_SETUP_KEY")"
  expect_output "/signup#setup=$SAVED_SETUP_KEY"

  new_locked_case setup-key-update-owned
  touch "$STATE/owner"
  run_setup "$update" ""
  expect_rc 0
  expect_no_setup_key_file
  expect_no_output "#setup="

  new_case setup-key-update-unlocked
  write_config 3.14.0 "80:80"
  add_container "$SECURITY_IMAGE" "80:80"; add_image "$SECURITY_IMAGE"
  run_setup "$update" ""
  expect_rc 0
  expect_no_container_env PAYRAM_SETUP_KEY_HASH
  expect_no_setup_key_file
  expect_no_output "first account"
  expect_not_called "root/exist"
}

# The certificate wizard recreates the container: the lock stays.
test_recreated_container_keeps_the_lock() {
  new_locked_case setup-key-recreate
  run_setup "get_payram_directories; load_configuration; reconfigure_container" ""
  expect_rc 0
  expect_container_env PAYRAM_SETUP_KEY_HASH "$(sha256_of "$SAVED_SETUP_KEY")"
}

# --show-setup-key, in every state.
test_show_setup_key() {
  new_locked_case setup-key-show
  run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_rc 0
  expect_output "http://203.0.113.7/signup#setup=$SAVED_SETUP_KEY"
  expect_not_called "^docker (stop|rm|run)"

  touch "$STATE/owner"
  run_setup "show_setup_key" ""
  expect_rc 0
  expect_no_output "#setup="
  expect_no_setup_key_file

  new_locked_case setup-key-show-stale
  echo "pr_setup_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB" > "$(setup_key_file)"
  run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_no_output "pr_setup_B"
  expect_output "--new-setup-key"

  new_locked_case setup-key-show-starting
  FAKE_UNHEALTHY="$SECURITY_IMAGE" run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_rc 0
  expect_output "#setup=$SAVED_SETUP_KEY"
  expect_output "still starting"

  new_case setup-key-show-nothing-installed
  run_setup "show_setup_key" ""
  expect_rc 1
  expect_output "PayRam is not installed"
}

# The address in the link is one a browser reaches, or says what to fill in.
test_signup_address() {
  local ports cert mode os ip want
  new_case setup-key-address
  while IFS='|' read -r ports cert mode os ip want; do
    run_setup "RETAINED_PORTS='$ports'; SSL_CERT_PATH='$cert'; SSL_MODE='$mode'; OS_FAMILY=$os; get_public_ip() { echo '$ip'; [[ -n '$ip' ]]; }; find_signup_address; echo \"<\$SIGNUP_ADDRESS|\$SIGNUP_ADDRESS_NOTE>\"" ""
    expect_output "<$want"
  done <<'ROWS'
80:80|||debian|203.0.113.7|http://203.0.113.7|>
8090:80|||debian|203.0.113.7|http://203.0.113.7:8090|>
80:80 443:443|/etc/letsencrypt/live/pay.example.com|letsencrypt|debian|203.0.113.7|https://pay.example.com|>
80:80||external|debian|203.0.113.7|http://203.0.113.7|Once your own HTTPS works
127.0.0.1:8090:80||external|debian|203.0.113.7|https://YOUR-PAYRAM-ADDRESS|In place of
80:80|||debian||http://YOUR-SERVER-IP|In place of YOUR-SERVER-IP
8090:80|||macos|203.0.113.7|http://localhost:8090|>
ROWS
}

# --new-setup-key: a new key while there is no account, and otherwise no change.
test_new_setup_key() {
  local key
  new_locked_case setup-key-new
  run_setup "$HAS_PUBLIC_IP new_setup_key" ""
  expect_rc 0
  key="$(cat "$(setup_key_file)")"
  if [[ "$key" =~ ^$SETUP_KEY_PATTERN$ && "$key" != "$SAVED_SETUP_KEY" ]]; then pass; else fail "the setup key was not replaced"; fi
  expect_container "$SECURITY_IMAGE" running
  expect_ports "80:80"
  expect_container_env PAYRAM_SETUP_KEY_HASH "$(sha256_of "$key")"
  expect_output "http://203.0.113.7/signup#setup=$key"
  expect_setup_key_kept_secret "$key"
  expect_not_called "^docker (pull|rmi|rm -v)"

  new_locked_case setup-key-new-owned
  touch "$STATE/owner"
  run_setup "new_setup_key" ""
  expect_rc 0
  expect_not_called "^docker (stop|rm|run)"

  new_locked_case setup-key-new-no-answer
  FAKE_UNHEALTHY="$SECURITY_IMAGE" run_setup "new_setup_key" ""
  expect_rc 1
  expect_output "Nothing was changed"
  expect_not_called "^docker (stop|rm|run)"

  new_case setup-key-new-old-version
  write_config 3.13.0 "80:80"
  add_container payramapp/payram:3.13.0 "80:80"; add_image payramapp/payram:3.13.0
  run_setup "$HAS_PUBLIC_IP new_setup_key" ""
  expect_rc 1
  expect_output "has no setup key"
  expect_not_called "^docker (stop|rm|run)"
}

# cut_off_after FUNCTION: the connection is lost right after FUNCTION has run.
cut_off_after() { printf 'eval "real_$(declare -f %s)"; %s() { real_%s "$@"; exit 130; }; ' "$1" "$1" "$1"; }
# expect_only_a_working_link: a link in the output has the key PayRam runs with.
expect_only_a_working_link() {
  local key
  key="$(grep -o -E "#setup=$SETUP_KEY_PATTERN" "$CASE_DIR/out" | head -1)"; key="${key#*=}"
  if [[ -z "$key" ]] || { [[ -f "$STATE/container/running" ]] && grep -q -x -F "PAYRAM_SETUP_KEY_HASH=$(sha256_of "$key")" "$STATE/container/env"; }; then
    pass
  else
    fail "shows a link that PayRam refuses"
  fi
}

# --new-setup-key cut off after each of its steps: --show-setup-key shows a link
# that works, or says what to run; that command then leads to one.
test_new_setup_key_cut_off() {
  local step stub want
  local main_with="check_privileges() { :; }; init_logging() { :; }; $HAS_PUBLIC_IP main"
  while IFS='|' read -r step want; do
    new_locked_case "setup-key-cut-off-$step"
    case "$step" in
      docker-rm) stub='docker() { command docker "$@" || return; if [[ "$1" == rm ]]; then exit 130; fi; }; ' ;;
      # Right before the next step (bash 3.2 cannot copy save_configuration).
      save_configuration) stub='reconfigure_container() { exit 130; }; ' ;;
      *) stub="$(cut_off_after "$step")" ;;
    esac
    run_setup "$stub $HAS_PUBLIC_IP new_setup_key" ""
    expect_rc 130
    run_setup "$HAS_PUBLIC_IP show_setup_key || exit 1" ""
    expect_only_a_working_link
    expect_no_output "not saved on this server"
    case "$want" in
      old) expect_output "#setup=$SAVED_SETUP_KEY" ;;
      new) expect_output "#setup=pr_setup_"; expect_no_output "$SAVED_SETUP_KEY" ;;
      *)
        expect_rc 1
        expect_no_output "#setup="
        expect_output "$want"
        # --new-setup-key names the same way out.
        run_setup "new_setup_key || exit 1" ""
        expect_rc 1
        expect_output "$want" ;;
    esac
    # An update takes over the new key, from every one of these states.
    run_setup "$main_with --update --unattended --tag=3.14.0" ""
    expect_rc 0
    run_setup "$HAS_PUBLIC_IP show_setup_key" ""
    expect_only_a_working_link
    expect_output "#setup=pr_setup_"
    # And so does the command itself.
    run_setup "$HAS_PUBLIC_IP new_setup_key" ""
    expect_rc 0
    expect_only_a_working_link
    expect_output "#setup=pr_setup_"
    if [[ -e "$(setup_key_file).next" ]]; then fail "the new key was not put in place"; else pass; fi
    expect_setup_key_kept_secret "$(cat "$(setup_key_file)")"
  done <<'ROWS'
save_setup_key|old
save_configuration|old
stop_payram|sudo docker start payram
docker-rm|--update --tag=3.14.0
run_payram_container|new
reconfigure_container|new
ROWS

  # Cut off twice: first with the new key in use, then before the next one is.
  new_locked_case setup-key-cut-off-twice
  run_setup "$(cut_off_after run_payram_container) new_setup_key" ""
  run_setup "reconfigure_container() { exit 130; }; new_setup_key" ""
  run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_only_a_working_link
  expect_output "#setup=pr_setup_"

  # A container that could not start (a taken port) has the new key.
  new_locked_case setup-key-new-no-start
  FAKE_RUN_FAIL=1 run_setup "new_setup_key || exit 1" ""
  expect_rc 1
  run_setup "$HAS_PUBLIC_IP show_setup_key || exit 1" ""
  expect_rc 1
  expect_no_output "#setup="
  expect_output "PayRam is not running"
  touch "$STATE/container/running"
  run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_output "#setup=pr_setup_"
  expect_only_a_working_link
}

# Docker cannot stop PayRam: no link as if there were a new key; the old one works.
test_new_setup_key_when_docker_cannot_stop_payram() {
  new_locked_case setup-key-new-stop-fails
  FAKE_STOP_FAIL=1 run_setup "$HAS_PUBLIC_IP new_setup_key || exit 1" ""
  expect_rc 1
  expect_no_output "#setup="
  expect_output "Docker could not restart PayRam"
  expect_output "--new-setup-key"
  run_setup "$HAS_PUBLIC_IP show_setup_key" ""
  expect_output "#setup=$SAVED_SETUP_KEY"

  # The first account made in the meantime ends both keys.
  touch "$STATE/owner"
  run_setup "show_setup_key" ""
  expect_no_setup_key_file
  if [[ -e "$(setup_key_file).next" ]]; then fail "the new key was not deleted"; else pass; fi
}

# The installer on a server where PayRam runs: without an account it names the
# sign-up link first; without an answer, only while a setup key is saved; with one never.
test_install_again_names_the_sign_up_link() {
  local again='check_existing_installation' said="nobody has an account yet" line_link line_reset
  new_locked_case install-again-no-account
  run_setup "$again" ""
  expect_rc 0
  expect_output "$said"
  line_link="$(grep -n -F -- "--show-setup-key" "$CASE_DIR/out" | head -1 | cut -d: -f1)"
  line_reset="$(grep -n -E -- "--(reset|update)" "$CASE_DIR/out" | head -1 | cut -d: -f1)"
  if [[ -n "$line_link" && -n "$line_reset" && "$line_link" -lt "$line_reset" ]]; then pass; else fail "--show-setup-key does not come before --reset and --update"; fi
  expect_no_output "$SAVED_SETUP_KEY"

  touch "$STATE/owner"
  run_setup "$again" ""
  expect_rc 0
  expect_no_output "$said"
  expect_no_output "--show-setup-key"
  expect_output "currently RUNNING"

  new_locked_case install-again-no-answer
  FAKE_UNHEALTHY="$SECURITY_IMAGE" run_setup "$again" ""
  expect_rc 0
  expect_no_output "$said"
  expect_output "still starting"
  expect_output "--show-setup-key"
  expect_output "currently RUNNING"
  rm "$(setup_key_file)"
  FAKE_UNHEALTHY="$SECURITY_IMAGE" run_setup "$again" ""
  expect_rc 0
  expect_no_output "--show-setup-key"

  # PayRam runs, but not for this user: no config.env here.
  new_locked_case install-again-no-config
  rm "$HOME_DIR/.payraminfo/config.env"
  run_setup "$again" ""
  expect_rc 0
  expect_output "as the user who installed PayRam"
  expect_output "currently RUNNING"
}

# With little disk space, "no" to the question stops --new-setup-key before
# anything changes; --show-setup-key changes nothing and does not ask.
test_setup_key_commands_on_a_small_disk() {
  local before
  new_locked_case setup-key-new-disk-no
  before="$(cat "$HOME_DIR/.payraminfo/config.env")"
  FAKE_DF_FREE_KB=1048576 run_setup "$HAS_PUBLIC_IP new_setup_key || exit 1" "n\n"
  expect_rc 1
  expect_output "Installation cancelled"
  expect_not_called "^docker (stop|rm|run|rename)"
  if [[ "$(cat "$HOME_DIR/.payraminfo/config.env")" == "$before" && "$(cat "$(setup_key_file)")" == "$SAVED_SETUP_KEY" ]]; then pass; else fail "the setup key was replaced after a no"; fi

  new_locked_case setup-key-new-disk-yes
  FAKE_DF_FREE_KB=1048576 run_setup "$HAS_PUBLIC_IP new_setup_key || exit 1" "y\n"
  expect_rc 0
  expect_output "#setup=pr_setup_"

  new_locked_case setup-key-show-disk
  FAKE_DF_FREE_KB=1048576 run_setup "$HAS_PUBLIC_IP show_setup_key || exit 1" ""
  expect_rc 0
  expect_no_output "Do you want to continue anyway"
  expect_output "#setup=$SAVED_SETUP_KEY"
}

# Names given on the command line run alone, so parts can run side by side.
TESTS="${*:-$(grep -E '^test_[a-z0-9_]+\(\)' "$0" | sed 's/().*//')}"
echo "Running setup_payram.sh update tests with $("$BASH_BIN" -c 'echo "bash $BASH_VERSION"')"
for t in $TESTS; do "$t"; done
echo "$PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
