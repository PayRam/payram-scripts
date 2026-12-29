# PayRam Self-Hosted Crypto Payment Gateway

☁️ **Deploy on DigitalOcean** — 1-click deploy, no terminal needed. PayRam comes preinstalled on the droplet:

<p align="center">
  <a href="https://marketplace.digitalocean.com/apps/payram?refcode=908d23f4758a&amp;action=deploy">
    <img src="assets/do-logo-horizontal-blue.svg" alt="Deploy PayRam on DigitalOcean" width="200">
  </a>
</p>

<p align="center">
  <a href="https://docs.payram.com/deployment-guide/digitalocean-1-click">DigitalOcean 1-Click deployment guide</a>
</p>

Or install onto a server you already have:

- **Standard setup** (full install + UI)
- **Agent setup** (single CLI flow for AI agents automation)

**Agent One-Line Setup** - Copy, paste, and run:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PayRam/payram-scripts/main/setup_payram_agents.sh)"
```

🚀 **Standard One-Line Setup** - Copy, paste, and run:

```bash
bash <(curl -fsSL https://payram.com/setup_payram.sh)
```

If you see a permissions error, rerun with:

```bash
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh)'
```

💡 **One-Line with Arguments** - Use the same pattern with flags:

```bash
# Fresh installation (default)
bash <(curl -fsSL https://payram.com/setup_payram.sh)

# Update existing installation
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'

# Complete reset (removes all data)
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --reset'

# Show the sign-up link for the first account again
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --show-setup-key'

# Testnet deployment
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --testnet'

# Specific Docker image tag
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --tag=latest'

# Help and usage
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --help'
```

Before it changes anything, `--update` copies PayRam's data to `~/.payram-backups`
(an external database is exported there instead). PayRam is offline while its data is
copied. If the new version does not start, the version you had is put back with its
data. Keep the backup private: it holds your keys. Add `--yes` to update without
questions, and `--tag=<version>` to choose the version.

### Create your account with the sign-up link

A new install (PayRam 3.14 or later) ends with your own sign-up link,
`http://<your-server>/signup#setup=pr_setup_…`. The part after `#` is the setup key:
without it nobody can create the first account, so a stranger cannot take over your
new server. Keep the link private.

- **Lost the link?** Run the installer with `--show-setup-key` on the server.
- **Lost the key too?** `--new-setup-key` makes a new one while there is no account yet
  (PayRam restarts; its data stays).
- **Installed without a terminal** (a script, first boot, a pipe)? The link is not printed,
  because that output can end up in a log. `--show-setup-key` shows it.
- **Keep the key off the server:** make it yourself (`pr_setup_` and 43 random characters)
  and pass only its SHA-256 to the install, as `PAYRAM_SETUP_KEY_HASH`.

The server keeps the key in `~/.payraminfo/setup-key` (mode 600) until the next install or
update run, or `--show-setup-key`, finds that the account exists, and then deletes it. PayRam
itself gets only the SHA-256. Installs made before this, and updates, are never asked for a key.

## 💎 What is PayRam?

PayRam is a **self-hosted cryptocurrency payment gateway** that enables businesses to accept crypto payments directly - **no middleman, no charge back, complete control**. Perfect for e-commerce, APIs, subscriptions, and any business wanting to embrace the future of payments.

## ✨ Key Features

- 🏛️ **Universal OS Support**: Ubuntu, Debian, CentOS, RHEL, Fedora, Arch Linux, Alpine, macOS
- 🐳 **Docker-Based**: Containerized deployment with automatic dependency management
- 🔐 **Security First**: Keys not stored on server for fund collection, AES-256 encryption, secure credential storage, SSL/TLS support
- 🌐 **Let's Encrypt Integration**: Automatic SSL certificate management
- 📊 **PostgreSQL Support**: External database integration with connection validation
- 🎨 **Enhanced UX**: Beautiful ASCII art banners and guided setup experience
- ⚡ **Quick Setup**: Complete gateway deployment in minutes

## 🚀 Quick Start

### Option 1: DigitalOcean 1-Click Droplet (Easiest)

The quickest way to get PayRam running. DigitalOcean provisions a droplet with
PayRam already installed — nothing to compile, configure, or paste into a terminal.

<p align="center">
  <a href="https://marketplace.digitalocean.com/apps/payram?refcode=908d23f4758a&amp;action=deploy">
    <img src="assets/do-logo-horizontal-blue.svg" alt="Deploy PayRam on DigitalOcean" width="200">
  </a>
</p>

**What the 1-click deploy does:**

- **Click the button above** — it opens the PayRam listing on the DigitalOcean Marketplace, then takes you to the droplet create page with the PayRam image already selected.
- **Choose a region and plan**, then click *Create Droplet*. That is the whole install — no setup script, no SSH, no manual Docker steps.
- **Give it 5-10 minutes.** On first boot the droplet pulls the PayRam Docker image and starts the service, so the dashboard is not reachable the instant the droplet turns green.
- **Open `http://<your_droplet_ip>`** in a browser to reach the PayRam dashboard.
- **Want shell access?** `ssh root@<your_droplet_ip>` — optional, only if you need it.
- **Finish setup** with the [PayRam onboarding guide](https://docs.payram.com/onboarding-guide/introduction).

Full walkthrough: **[DigitalOcean 1-Click deployment guide](https://docs.payram.com/deployment-guide/digitalocean-1-click)**

**Older droplet, no Update button?** Run `bash <(curl -fsSL https://payram.com/setup_payram.sh) --update` on it once, as root.

Marketplace listing: <https://marketplace.digitalocean.com/apps/payram>

### Option 2: Direct Install (Recommended for existing servers)
```bash
bash <(curl -fsSL https://payram.com/setup_payram.sh)
```

**Without questions** (scripts, images): add `--mainnet --unattended` or `--testnet --unattended`.
PayRam starts on HTTP port 80 with its built-in database, or with the external one in
`POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DATABASE`, `POSTGRES_USERNAME` and
`POSTGRES_PASSWORD` (exported; with `sudo`, add `--preserve-env=` and their names).
Afterwards, run it with `--show-setup-key` to see your sign-up link.

### Option 3: One-Line with Arguments
```bash
# If the script asks for root privileges, rerun with sudo at the beginning
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'
```

### Option 4: Download and Run
```bash
curl -O https://raw.githubusercontent.com/PayRam/payram-scripts/main/setup_payram.sh
chmod +x setup_payram.sh
sudo ./setup_payram.sh
```

### Option 5: Clone Repository
```bash
git clone https://github.com/PayRam/payram-scripts.git
cd payram-scripts
sudo ./setup_payram.sh
```

## 🛠️ Advanced Usage

### Command Line Options

#### Local Script Execution:
```bash
# Fresh installation (default)
sudo ./setup_payram.sh

# Update existing installation
sudo ./setup_payram.sh --update

# Testnet deployment
sudo ./setup_payram.sh --testnet

# Specific Docker image tag
sudo ./setup_payram.sh --tag=latest

# Complete reset (removes all data)
sudo ./setup_payram.sh --reset

# Help and usage
sudo ./setup_payram.sh --help
```

#### One-Line Remote Execution:
```bash
# Fresh installation (default)
bash <(curl -fsSL https://payram.com/setup_payram.sh)

# Update existing installation
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'

# Testnet deployment  
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --testnet'

# Specific Docker image tag
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --tag=latest'

# Complete reset (removes all data)
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --reset'
```

## 📋 Requirements

### System Requirements
- **CPU**: 2 cores
- **RAM**: 4 GB
- **Storage**: 50 GB SSD — the installer refuses to continue below 5 GB free and recommends 10 GB
- **OS**: Ubuntu 22.04, or another supported distribution — Debian, CentOS, RHEL, Fedora, Arch, Alpine, macOS
- **Network**: Internet connection for Docker images and dependencies

### Automatic Dependencies
The script automatically installs:
- Docker
- PostgreSQL client tools
- SSL certificate utilities
- Required system packages

## 🔧 Configuration

### Database Options
1. **External PostgreSQL** (Recommended)
   - Better performance and reliability
   - Automatic connection testing
   - Backup and scaling capabilities

2. **Internal Database**
   - Quick setup for testing
   - Single container deployment

### SSL Certificate Options
1. **Let's Encrypt** (Recommended)
   - Free SSL certificates
   - Automatic renewal: checked every day; PayRam pauses for a moment when it is due
   - Domain validation

   Installed before 3.15? Run the installer with `--update` once: until then the
   renewal cannot work and HTTPS ends after 90 days.

2. **Custom Certificates**
   - Bring your own SSL certs
   - Enterprise CA support

3. **Skip SSL**
   - For development/testing
   - Behind load balancer/proxy

## 🔐 Security Features

- **AES-256 Encryption**: Hot wallet and sensitive data protection; the key lives in the keys folder (`~/.payram-core/keys`), which you must back up
- **Secure Storage**: Configuration files with restricted permissions (600)
- **Privilege Separation**: Root access only when necessary
- **Database Security**: Encrypted connection strings and .pgpass files
- **SSL/TLS**: HTTPS encryption with automatic certificate management

## 📁 File Structure

```
/home/$USER/.payraminfo/          # Configuration directory
├── config.env                   # Main configuration file
├── setup-key                    # Setup key for the first account (deleted once it exists)
├── aes/                         # Install key files of installs made before v3.14 (left in place, no new ones)
└── ssl/                         # SSL certificates

/home/$USER/.payram-core/         # Application data
├── keys/                        # The keys folder: install.key (mode 0400). BACK THIS UP
├── db/postgres/                 # Internal database storage
└── log/supervisord/             # Application logs
```

### 🔑 The install key and the keys folder

The install key decrypts your hot wallet keys. From v3.14 it is stored in
`~/.payram-core/keys/install.key` (mode 0400) and read by PayRam from there;
it is no longer in the container's environment, and no file is named after it.

**Back up the whole keys folder together with the database.** A database
backup alone cannot be restored without the key, and the hot wallet cannot be
recovered without it:

```bash
sudo tar -czf payram-keys-backup.tar.gz -C ~/.payram-core keys
```

Installs from before v3.14 are migrated by the next `--update`: the key is
written to `keys/install.key`, which the v3.14 container adopts; it is never
passed in the container's environment. The old `~/.payraminfo/aes/<key>` file
is offered for secure removal once PayRam has started on the key file.

### ⚙️ Optional container settings

Set these in the environment of the run; they are saved in `config.env` and
kept on every update (plain `sudo` drops the environment, so pass them with `env`):

| Variable | Purpose |
|----------|---------|
| `PAYRAM_API_LISTEN` | Bind host of the API. Default `127.0.0.1` (v3.14); `0.0.0.0` restores the earlier all-interfaces behaviour. An install that publishes port 8080 and moves from before v3.14 to v3.14 or newer keeps `0.0.0.0` automatically (a notice says so); an install already on v3.14 is never changed. Set `127.0.0.1` (or drop the 8080 mapping) to close it |
| `PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS` | Allow webhooks to private addresses |
| `PAYRAM_GEO_LOOKUP_URL` | IP lookup service URL |
| `PAYRAM_SETUP_KEY_HASH` | SHA-256 (64 hex characters) of the setup key for the first account. A new install sets it itself |
| `POSTGRES_SSLMODE` | TLS of the database connection: `disable`, `allow`, `prefer`, `require`, `verify-ca` or `verify-full`. Leave it unset and a new external database gets the strongest mode that connects, without a question: `verify-full` with a CA file (below), else `require` (always encrypted), and `prefer` only when the server offers no TLS, with a warning. Set it (advanced) and it is used as given, never weakened. The bundled database keeps `prefer` (it is reached inside the container only) and refuses a mode that needs TLS. An existing install keeps its saved value; an external database on `disable`, `allow` or `prefer` is warned about on every run |

For `verify-full` (or `verify-ca`) with a database whose certificate comes from a
private CA (RDS, Cloud SQL, DigitalOcean, Supabase), copy the CA certificate (PEM)
to `~/.payram-core/tls/db-ca.crt` (the data folder, kept by every update). PayRam's
connection, this installer's pre-update backup and the updater's backup all use it.
PayRam 3.15 and later read it; older versions connect encrypted (`require`) without
checking the certificate. Put it there before installing (or before `--update`). With the file and
`require`, the certificate chain is checked too (`verify-ca`). The installer
also adds one marked `PGSSLROOTCERT` line to `/etc/payram/updater.env`, so the
updater's backups check the database the same way, with any updater version.

```bash
sudo env PAYRAM_API_LISTEN=0.0.0.0 bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'
```

## 🚨 Troubleshooting

### Common Issues

**One-Line Command Arguments**: Use process substitution so the interactive menu still works:
```bash
# Correct syntax for one-liner with arguments
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --reset'

# Incorrect (won't work)
curl -fsSL https://payram.com/setup_payram.sh | bash
```

**Permission Denied**: Rerun with `sudo` at the beginning
```bash
sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh)'
```

**Docker Not Found**: Script will install Docker automatically
```bash
# Manual Docker installation check
docker --version
```

**Port Conflicts**: PayRam publishes port 80, plus 443 when TLS terminates in the container. Check both are free:
```bash
sudo lsof -i :80 -i :443
```

**SSL Certificate Issues**: Verify domain DNS points to your server
```bash
dig +short yourdomain.com
```

### Log Files
- **Setup Log**: `/tmp/payram-setup.log` (falls back to `$HOME/payram-setup.log` if `/tmp` is not writable)
- **Application Logs**: `~/.payram-core/log/supervisord/`
- **Docker Logs**: `docker logs payram`


## 🤖 Agent / Headless CLI

> **For AI agents and automated workflows only.** These scripts are currently in testing and are not intended for regular client use.

If you are an AI agent (or building agent-based integrations), the following scripts provide a headless CLI for PayRam operations:

| Script | Purpose |
|--------|---------|
| `setup_payram_agents.sh` | Single agent entrypoint for install and headless operations |

### Quick Start (Agents)

```bash
# 1. Start PayRam locally (one-step flow)
./setup_payram_agents.sh

# 2. Sign in or set up
./setup_payram_agents.sh setup      # first time
./setup_payram_agents.sh signin     # subsequent times

# 3. Create a payment link
./setup_payram_agents.sh create-payment-link
```

For full agent documentation, see [`docs/PAYRAM_HEADLESS_AGENT.md`](docs/PAYRAM_HEADLESS_AGENT.md).

## 🛍️ Shopify Integration (Optional)

Accept crypto payments directly on your Shopify store. The Shopify connector is an **optional add-on** — install Payram first, then run the Shopify installer separately.

**One-Line Setup:**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PayRam/payram-scripts/main/setup_payram_shopify.sh)"
```

The installer only requires Docker. It handles Shopify CLI authentication, deploys the checkout UI extension, and starts the connector container automatically.

**Reset an existing installation:**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PayRam/payram-scripts/main/setup_payram_shopify.sh)" --reset
```

For the full setup walkthrough, environment variables reference, architecture diagram, and update instructions, see [`docs/PAYRAM_SHOPIFY_CONNECTOR.md`](docs/PAYRAM_SHOPIFY_CONNECTOR.md).

---

## 🤝 Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test on multiple OS distributions
5. Submit a pull request

## 📄 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## 🆘 Support

- **GitHub Issues**: [Report bugs and request features](https://github.com/PayRam/payram-scripts/issues)
- **Documentation**: [Full setup guide](https://docs.payram.com)
- **Community**: [Discord server](https://discord.gg/payram)

---

**PayRam** - Empowering businesses with decentralized payment infrastructure. No middleman, no fees, complete control. 🚀💎
