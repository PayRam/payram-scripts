# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Deployment & operations tooling for the **self-hosted PayRam crypto payment gateway**. It does **not** contain the gateway application — that ships as the `payramapp/payram` Docker image, built from other repos (`payram-core`, `payram-frontend`, …). Those repos are **read-only** from here; this repo only installs, configures, updates, and drives that image.

Everything is shell + a little Node. There is no compiled app and no package manager at the repo root. `tests/` holds shell tests that run the scripts' real functions against a stand-in `docker`/`curl` (`tests/fake-bin`).

## The three entrypoints

| Script | Role |
|--------|------|
| `setup_payram.sh` (~4k lines) | Primary installer/updater for the full gateway (Docker + UI). Fresh install, `--update`, `--reset`, `--testnet`/`--mainnet`, `--tag=<ver>`. |
| `setup_payram_agents.sh` | Headless CLI for AI agents / automation — installs *and* operates PayRam over its REST API (signin, config, wallet deploy, payment links). Still in testing; not for regular clients. |
| `setup_payram_shopify.sh` | Optional add-on installer for the Shopify "Pay with Crypto" connector (Docker-only; handles Shopify CLI auth + deploys the checkout extension). |

`scripts/` holds Node helpers the agent flow invokes; `updater-configs/` holds JSON read by the in-container self-updater; `docs/` documents the agent and Shopify flows.

## Critical distribution model (read before editing any script)

These scripts are consumed by **piping `main` directly from the network**, not by cloning:

```bash
bash <(curl -fsSL https://payram.com/setup_payram.sh)                 # payram.com mirror
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PayRam/payram-scripts/main/setup_payram_agents.sh)"
```

Consequences that shape every change:
- **Merging to `main` makes a script instantly live** to every remote one-liner user. Treat `main` as production.
- **A script cannot assume sibling files exist on disk.** `setup_payram_agents.sh` bootstraps its own helpers (`ensure_assets`) by fetching `scripts/*.js` + `package.json` from `raw.githubusercontent.com/...`; if you add a runtime dependency file, wire it into that fetch list too.
- Must stay self-contained and idempotent; the one-liner form uses process substitution (`bash <(...)`) specifically so the interactive menu still reads from a TTY — never break that by assuming `curl ... | bash`.

## Commands

```bash
# Syntax-check before anything (this repo's de-facto "test" — see IMPLEMENTATION_SUMMARY.md)
bash -n setup_payram.sh
bash -n setup_payram_agents.sh
bash -n setup_payram_shopify.sh

# Update-path and agent tests: no real container, image or network is touched.
# Run as a regular user, on macOS bash 3.2 (/bin/bash) and on bash 5.
bash tests/setup_payram_update_test.sh
bash tests/setup_payram_update_test.sh test_new_setup_key   # only the named tests
bash tests/setup_payram_agents_mcp_test.sh
bash tests/setup_payram_agents_signin_test.sh
bash tests/setup_payram_agents_api_key_test.sh

# Run the installer locally (root needed for system/Docker changes)
sudo ./setup_payram.sh --testnet          # recommended for first run
sudo ./setup_payram.sh --update --tag=vX.Y.Z
sudo ./setup_payram.sh --reset            # must type DELETE to confirm

# Headless agent flow (no sudo unless it installs)
./setup_payram_agents.sh                  # one-step: network prompt -> setup/signin/config/wallet/payment
./setup_payram_agents.sh status|signin|ensure-config|ensure-wallet|deploy-scw|create-payment-link

# Node helpers (run from repo root; deps live in scripts/)
cd scripts && npm ci && cd ..
node scripts/generate-deposit-wallet.js       # BTC xpub  (m/44'/0'/0')  -> {mnemonic, xpub}
node scripts/generate-deposit-wallet-eth.js   # ETH xpub  (m/44'/60'/0') -> {mnemonic, xpub}
node scripts/deploy-scw-eth.js                # deploy + register one EVM SCW deposit wallet
```

No linter is configured. Manual testing across OS families is the expected validation (see README requirements).

## Architecture notes

### `setup_payram.sh` — one monolithic file, organized in function bands
Built around a **single OS-detection function** (`detect_system_info`) whose output (family/distro/pkg-manager/service-manager) feeds universal wrappers (`pkg_install`, `service_start`, …) so there is no per-OS branching duplicated through the file. Bands, in order: core utils (logging, `show_progress`, `print_color`, `check_privileges`) → system detection/validation → Docker & PostgreSQL install → interactive config (DB, SSL, ports) → container lifecycle (`deploy_payram_container`, `update_payram_container`, `reset_payram_environment`) → health check → banners/menu → `main` (arg parsing). When adding OS support or a config step, extend the relevant band and reuse the universal wrappers — do not add OS-specific blocks.

### Runtime state (on the host, gitignored)
- `~/.payraminfo/` — `config.env` (chmod 600), `setup-key` (until the first account exists), `ssl/` certs, and the agent's tokens, agent key and wallet state. `aes/<key>` files exist only on installs made before v3.14 (read for migration, never created now). **Fund-collection keys are never stored server-side.** (The agent deletes any `mcp.bin`/`mcp.bin.sha256`/`mcp.bin.version`/`mcp-server.pid` left by the retired analytics MCP server.)
- `~/.payram-core/` — bind-mounted at `/root/payram` in the container: `keys/install.key` (the install key, 0400; the container reads it; `keys/.install-key-in-file` appears once the container has stored it — see "Install key" below), `db/`, `log/`.
- `run_local.sh`-style local runs use repo-local `.payraminfo/` / `.payram-core/` (both gitignored).

### Install key (v3.14) and optional container settings
- The key is `$PAYRAM_CORE_DIR/keys/install.key`, written by `persist_install_key` (umask 077, temp file + rename, never replaces an existing file). `resolve_install_key` (called by `load_configuration`) picks it from: the key file → `AES_KEY` in config.env → the single `~/.payraminfo/aes/<key>` file.
- `run_payram_container` passes `-e AES_KEY` (by name; the value is exported only for that one `docker run`, never on the command line) only when `install_key_env_needed`: the target image is older than 3.14. A v3.14 image reads `keys/install.key`, which is written before the container starts, so it is never handed the key (it would stay in `docker inspect`). config.env carries `AES_KEY` only until `install.key` exists.
- One version rule (`payram_image_version` for the version, `SECURITY_RELEASE_VERSION` = 3.14.0 for the gate; 3.13.x is the Smart Bridge hotfix line and counts as older): the image's `org.opencontainers.image.version` label first (arm64 images add `-arm64`), then a numeric tag. Unknown = treated as older than 3.14, with a warning.
- **Setup key** (the band "SETUP KEY"; design in payram-core `docs/features/agent-keys.md`, "Install"): a new install on an image that is not known to be older than 3.14 makes `pr_setup_…` in `deploy_payram_container`, before the first start. The key goes only to `~/.payraminfo/setup-key` (600, not mounted in the container); its SHA-256 is `PAYRAM_SETUP_KEY_HASH`, one of `PASSTHROUGH_ENV_VARS`, so updates and recreates keep it. `report_setup_key` runs last in an install or update: it asks PayRam (`/api/v1/member/root/exist`) and prints the link, or deletes the key once the first account exists. Without a hash, only a new install (of a version older than 3.14) reports: it says that anyone can sign up. An update stays silent. `--new-setup-key` keeps the new key in `setup-key.next` until the container has its hash; `read_setup_key` compares with the container's hash (config.env's only when there is no container) and then puts it in place, so a run that was cut off never shows a link PayRam refuses. An install run again on a running PayRam without an account names `--show-setup-key` (`check_existing_installation`). Never pass the key to `log`, a command line, config.env or the container, and never print it when stdout is not a terminal (first boot and cloud-init log it), except for `--show-setup-key` and `--new-setup-key`.
- `PAYRAM_API_LISTEN`, `PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS`, `PAYRAM_GEO_LOOKUP_URL`, `POSTGRES_SSLMODE` (`PASSTHROUGH_ENV_VARS`): run environment → config.env → the existing container's environment; validated by character set (config.env is sourced as root); a changed value makes a same-version update recreate instead of restart.
- Database TLS (3.15): no question. `select_database_tls` connects with the strongest mode that works: an explicit `POSTGRES_SSLMODE` as given (never weakened); with a usable CA file `verify-full` then `require` (a file that does not match is an error, never plain text); else `require` then `prefer` (server without TLS, warned). Bundled stays `prefer` and refuses `require`/`verify-*` (`check_bundled_database_sslmode`). The CA certificate is `$PAYRAM_CORE_DIR/tls/db-ca.crt` (`database_ca_file`): core uses it as `sslrootcert`; the in-container pre-update `pg_dump` and the host `psql` test (`host_database_tls_env`) use it too. `sync_updater_database_ca` keeps one marked `PGSSLROOTCERT` line in `/etc/payram/updater.env`, so updaters of every version (all pass their environment to the host `pg_dump`) back up with the same trust root. `warn_database_tls` prints the one-line fix for an external database on `disable`/`allow`/`prefer`.
- `carry_api_listen_for_published_api` (owner decision 2026-12-05: what works today keeps working; the updater applies the same rule; decided by `publishes_api_port`, which reads `PUBLISH_ARGS`, so the legacy fallback set counts too): one rule with the updater (round 3, N4): `0.0.0.0` is set only when the OLD image is below 3.14 (`remember_previous_image_version`, read before the target is chosen), the NEW image is 3.14+, the container publishes 8080 and `PAYRAM_API_LISTEN` is empty; an install already on 3.14+ is never changed, so one that closed 8080 stays closed. An existing install that publishes 8080 moving to a v3.14+ image gets `0.0.0.0` (v3.14 binds loopback, so its published 8080 would go dead); new installs keep loopback. Opt out with `PAYRAM_API_LISTEN=127.0.0.1`.
- Going below 3.14: `deploy_payram_container_update` reads the running version before the download, and when a running v3.14+ container goes to a target known to be older it runs `docker exec payram /payram prepare-rollback` (exit 0 continues; 2 refuses with core's text; 3 or an unexpected exit runs `restore_payram_after_failed_prepare`: `cancel-rollback` while the container is up, `docker restart`, wait for health; a stopped prepared container is replaced from the same image and spec, never started). A prepared container is never `docker start`ed (core's lock refuses it): the messages say how to replace it. A stale marker on a running 3.13 or older, an unknown or newer target, and a stopped container skip it.
- The generated key must be 64 hex characters (`generate_aes_key`); `persist_install_key` only needs one line of visible characters, so a key migrated from an older install keeps any format.
- Database backup hints come from `print_database_backup_hint` (one `BUNDLED_DB_DUMP_COMMAND`); an external database gets "use your database host's own backup". `database_is_bundled` is the one test for it.
- Tests: `tests/setup_payram_update_test.sh` pins all of this; `tests/fake-bin/docker` records the container environment and models core's rollback lock (`container/prepared`).

### `setup_payram_agents.sh` — headless operator
Subcommand dispatcher (`headless_main` → `cmd_*`) plus a guided `flow_main`. Talks to the running gateway's REST API at `PAYRAM_API_URL` (default `http://localhost:8080`) — endpoints like `/api/v1/signin`, `/api/v1/external-platform`, `/api/v1/member/root/exist`. Runs the Node helpers either on the host or inside Docker via `PAYRAM_NODE_MODE` (default `docker`), rewriting `localhost`/`127.0.0.1` → `host.docker.internal` so a containerized node can reach a host-port API. Also manages auth tokens (`ensure_token`/`refresh_token`). The analytics MCP server it used to launch is **retired** (no caller authentication, and callers could redirect the dashboard token): every run stops an instance an earlier version started and deletes its files, `start-mcp-server` only says it is retired, and `--skip-mcp-server` / `--mcp-port` / `PAYRAM_SKIP_MCP_SERVER` are accepted and ignored. A built-in MCP in PayRam will replace it. The wallet helpers mirror the frontend's `DepositWalletDeployDialog` flow but sign locally instead of in a browser.

### `updater-configs/` — consumed by the in-container updater, not by these scripts
- `upgrade-policy.json` — `latest`, full `releases` list, `breakpoints` (versions requiring a manual stop, e.g. 2.0.0), `arch_support` (e.g. arm64 floor), `dashboard_max`. Every install reads it from `main`. Don't edit it by hand: the core release (`release-image.yml` → `.github/scripts/update-upgrade-policy.sh` in payram-core) commits the new version to `develop` and opens the `develop` → `main` PR. Merging that PR is the moment installs are offered the update.
- `runtime-manifest.json` — image repo (`payramapp/payram`) and health endpoint (`/api/v1/health`).

## Releases & commits

**`main` is live.** New installs download these scripts from `main`, and every install reads the update feed from `main`. So work lands on `develop` and reaches `main` only at release (phase 4), through the automated policy PR. If `develop` holds installer work for a later release, put only the `upgrade-policy.json` change on `main` through its own PR. The four phases and the release order are in [payram-core CONTRIBUTING.md](https://github.com/PayRam/payram-core/blob/develop/CONTRIBUTING.md).

Releases are **semantic-release** (Angular preset), triggered manually via the `Release` GitHub Action (`workflow_dispatch` on `main`), and announced to Slack. **Commit messages drive version bumps**, so use Conventional Commit types:

- `feat:` → minor · `fix:` / `refactor:` → patch · breaking change → major
- `chore:` / `docs:` / `test:` / `ci:` → **no release**

`@semantic-release/github` tags and creates the GitHub release; there is no separate version file to bump in this repo (gateway versions live in `updater-configs/upgrade-policy.json`).
