#!/bin/bash
set -euo pipefail

# =============================================================================
# PayRam Universal Setup Script v3
# =============================================================================
# A universal, cross-platform setup script for PayRam crypto payment gateway
# Supports: Ubuntu, Debian, CentOS, RHEL, Fedora, Arch, Alpine
# =============================================================================

# --- GLOBAL SYSTEM INFORMATION ---
# Note: declare -g (bash 4.2+) is not used here; plain assignments work on bash 3.2+ (macOS default)
OS_FAMILY=""
OS_DISTRO=""
OS_VERSION=""
PACKAGE_MANAGER=""

# Initialize original user information early
if [[ -n "${SUDO_USER:-}" ]]; then
  ORIGINAL_USER="$SUDO_USER"
  ORIGINAL_HOME=$(eval echo "~$SUDO_USER")
else
  ORIGINAL_USER="$(whoami)"
  ORIGINAL_HOME="$HOME"
fi
SERVICE_MANAGER=""
INSTALL_METHOD=""
SCRIPT_DIR="${PWD}"
LOG_FILE="/tmp/payram-setup.log"
PAYRAM_REMOTE_URL="https://payram.com/setup_payram.sh"
# Initialize directory variables with defaults
PAYRAM_INFO_DIR="${HOME}/.payraminfo"
PAYRAM_CORE_DIR="${HOME}/.payram-core"

build_remote_command() {
  local mode="${1:-sudo}"
  shift || true
  local args="$*"

  if [[ "$mode" == "sudo" ]]; then
    if [[ -n "$args" ]]; then
      printf "sudo bash -c 'bash <(curl -fsSL %s) %s'" "$PAYRAM_REMOTE_URL" "$args"
    else
      printf "sudo bash -c 'bash <(curl -fsSL %s)'" "$PAYRAM_REMOTE_URL"
    fi
  else
    if [[ -n "$args" ]]; then
      printf "bash <(curl -fsSL %s) %s" "$PAYRAM_REMOTE_URL" "$args"
    else
      printf "bash <(curl -fsSL %s)" "$PAYRAM_REMOTE_URL"
    fi
  fi
}

# --- CORE UTILITY FUNCTIONS ---

# Enhanced logging with timestamps
log() {
  local level="$1"
  shift
  local message="$*"
  local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  echo "[$timestamp] [$level] $message" >> "$LOG_FILE"
  
  case "$level" in
    ERROR) print_color "red" "❌ $message" ;;
    WARN) print_color "yellow" "⚠️  $message" ;;
    INFO) print_color "blue" "ℹ️  $message" ;;
    SUCCESS) print_color "green" "✅ $message" ;;
    DEBUG) [[ "${DEBUG:-0}" == "1" ]] && print_color "gray" "🔍 $message" ;;
    *) echo "$message" ;;
  esac
}

# Progress indicator with improved spacing
show_progress() {
  local current=$1
  local total=$2
  local description="$3"
  local percent=$((current * 100 / total))
  local completed=$((current * 50 / total))
  local remaining=$((50 - completed))
  
  # Add space above progress bar
  echo
  
  printf "🚀 [%s%s] %d%% - %s" \
    "$(printf "%${completed}s" | tr ' ' '=')" \
    "$(printf "%${remaining}s" | tr ' ' '-')" \
    "$percent" \
    "$description"
    
  if [[ $current -eq $total ]]; then
    echo
    # Add space below when progress is complete
    echo
  else
    echo
    # Add space below for ongoing progress
    echo
  fi
}

# Check if script is run as root (with better UX)
check_privileges() {
  if [ "$(id -u)" -ne 0 ]; then
    local rerun_command
    rerun_command="$(build_remote_command sudo "$@")"

    log "ERROR" "This script requires root privileges for system modifications"
    echo
    print_color "yellow" "Please rerun with sudo at the beginning, for example:"
    print_color "blue" "  $rerun_command"
    echo
    exit 1
  fi
  
  # Update user info if running as root via sudo
  if [[ "$(id -u)" -eq 0 && -n "${SUDO_USER:-}" ]]; then
    ORIGINAL_USER="$SUDO_USER"
    ORIGINAL_HOME=$(eval echo "~$SUDO_USER")
  elif [[ "$(id -u)" -eq 0 ]]; then
    ORIGINAL_USER="root"
    ORIGINAL_HOME="/root"
  fi
  
  log "INFO" "Running as root, original user: $ORIGINAL_USER"
}

# --- SYSTEM DETECTION MODULE ---

# Comprehensive OS detection
detect_system_info() {
  log "INFO" "Detecting system information..."
  show_progress 1 10 "Analyzing operating system..."
  
  # Initialize variables
  OS_FAMILY=""
  OS_DISTRO=""
  OS_VERSION=""
  PACKAGE_MANAGER=""
  SERVICE_MANAGER=""
  INSTALL_METHOD=""
  
  # Detect OS type
  if [[ "$OSTYPE" == "darwin"* ]]; then
    OS_FAMILY="macos"
    OS_DISTRO="macos"
    OS_VERSION=$(sw_vers -productVersion 2>/dev/null || echo "unknown")
    PACKAGE_MANAGER="brew"
    SERVICE_MANAGER="launchctl"
    INSTALL_METHOD="homebrew"
    
  elif [[ "$OSTYPE" == "msys" || "$OSTYPE" == "cygwin" ]]; then
    OS_FAMILY="windows"
    OS_DISTRO="windows"
    PACKAGE_MANAGER="none"
    SERVICE_MANAGER="none"
    INSTALL_METHOD="manual"
    
  elif [[ -f /etc/os-release ]]; then
    source /etc/os-release
    OS_DISTRO="${ID:-unknown}"
    OS_VERSION="${VERSION_ID:-unknown}"
    
    # Determine OS family and capabilities
    case "$OS_DISTRO" in
      ubuntu|debian|raspbian|mint|pop|elementary|kali|linuxmint)
        OS_FAMILY="debian"
        PACKAGE_MANAGER="apt"
        INSTALL_METHOD="official"
        ;;
      centos|rhel|rocky|almalinux|ol|amzn)
        OS_FAMILY="rhel"
        PACKAGE_MANAGER="yum"
        [[ -x "$(command -v dnf)" ]] && PACKAGE_MANAGER="dnf"
        INSTALL_METHOD="official"
        ;;
      fedora)
        OS_FAMILY="fedora"
        PACKAGE_MANAGER="dnf"
        INSTALL_METHOD="official"
        ;;
      opensuse*|sles)
        OS_FAMILY="opensuse"
        PACKAGE_MANAGER="zypper"
        INSTALL_METHOD="official"
        ;;
      arch|manjaro|endeavouros|artix)
        OS_FAMILY="arch"
        PACKAGE_MANAGER="pacman"
        INSTALL_METHOD="official"
        ;;
      alpine)
        OS_FAMILY="alpine"
        PACKAGE_MANAGER="apk"
        INSTALL_METHOD="official"
        ;;
      void)
        OS_FAMILY="void"
        PACKAGE_MANAGER="xbps"
        INSTALL_METHOD="fallback"
        ;;
      *)
        # Fallback: check ID_LIKE for derivative distros (e.g. raspbian has ID_LIKE=debian)
        local id_like="${ID_LIKE:-}"
        if [[ "$id_like" == *"debian"* || "$id_like" == *"ubuntu"* ]]; then
          OS_FAMILY="debian"
          PACKAGE_MANAGER="apt"
          INSTALL_METHOD="official"
        elif [[ "$id_like" == *"rhel"* || "$id_like" == *"centos"* || "$id_like" == *"fedora"* ]]; then
          OS_FAMILY="rhel"
          PACKAGE_MANAGER="dnf"
          [[ -x "$(command -v yum)" ]] && PACKAGE_MANAGER="yum"
          [[ -x "$(command -v dnf)" ]] && PACKAGE_MANAGER="dnf"
          INSTALL_METHOD="official"
        else
          OS_FAMILY="linux"
          PACKAGE_MANAGER="unknown"
          INSTALL_METHOD="fallback"
        fi
        ;;
    esac
    
    # Detect service manager
    if [[ -x "$(command -v systemctl)" ]] && systemctl --version &>/dev/null; then
      SERVICE_MANAGER="systemd"
    elif [[ -x "$(command -v service)" ]]; then
      SERVICE_MANAGER="sysvinit"
    elif [[ -x "$(command -v rc-service)" ]]; then
      SERVICE_MANAGER="openrc"
    else
      SERVICE_MANAGER="unknown"
    fi
    
  else
    # Fallback detection
    if command -v uname &>/dev/null; then
      local uname_s=$(uname -s)
      case "$uname_s" in
        Linux) OS_FAMILY="linux"; INSTALL_METHOD="fallback" ;;
        Darwin) OS_FAMILY="macos"; INSTALL_METHOD="homebrew" ;;
        *) OS_FAMILY="unknown"; INSTALL_METHOD="manual" ;;
      esac
    else
      OS_FAMILY="unknown"
      INSTALL_METHOD="manual"
    fi
  fi
  
  show_progress 3 10 "System detection complete"

  # macOS: root can't reach Colima's user-owned socket without DOCKER_HOST
  if [[ "$OS_FAMILY" == "macos" ]]; then
    local colima_socket="$ORIGINAL_HOME/.colima/default/docker.sock"
    if [[ -S "$colima_socket" ]]; then
      export DOCKER_HOST="unix://$colima_socket"
      log "INFO" "macOS: DOCKER_HOST set to Colima socket ($colima_socket)"
    else
      log "WARN" "macOS: Colima socket not found at $colima_socket — Docker commands may fail if Colima is not running"
    fi
  fi

  # Display results
  log "SUCCESS" "System Detection Results:"
  log "INFO" "  OS Family: $OS_FAMILY"
  log "INFO" "  Distribution: $OS_DISTRO"
  log "INFO" "  Version: $OS_VERSION"
  log "INFO" "  Package Manager: $PACKAGE_MANAGER"
  log "INFO" "  Service Manager: $SERVICE_MANAGER"
  log "INFO" "  Install Method: $INSTALL_METHOD"
  
  # Validate compatibility
  validate_system_compatibility
}

validate_system_compatibility() {
  show_progress 4 10 "Validating system compatibility..."
  
  case "$OS_FAMILY" in
    macos|debian|rhel|fedora|arch|alpine)
      log "SUCCESS" "System is fully supported"
      ;;
    linux)
      log "WARN" "Limited support - will attempt fallback installation"
      ;;
    windows)
      log "ERROR" "Windows is not directly supported. Please use WSL2 or Docker Desktop"
      print_color "yellow" "Setup instructions:"
      print_color "blue" "  1. Install WSL2: https://docs.microsoft.com/en-us/windows/wsl/install"
      print_color "blue" "  2. Install Ubuntu in WSL2"
      print_color "blue" "  3. Run this script inside WSL2"
      exit 1
      ;;
    unknown)
      log "ERROR" "Unsupported operating system detected"
      print_color "yellow" "Please install Docker and PostgreSQL manually, then run:"
      print_color "blue" "  curl -fsSL https://get.docker.com | sh"
      exit 1
      ;;
  esac
}

# --- UNIVERSAL PACKAGE MANAGEMENT MODULE ---

# Universal package manager wrapper
pkg_update() {
  log "INFO" "Updating package lists for $PACKAGE_MANAGER..."
  
  case "$PACKAGE_MANAGER" in
    apt)
      DEBIAN_FRONTEND=noninteractive apt update -qq
      ;;
    yum)
      yum check-update || true
      ;;
    dnf)
      dnf check-update || true
      ;;
    zypper)
      zypper refresh -q
      ;;
    pacman)
      pacman -Sy --noconfirm
      ;;
    apk)
      apk update -q
      ;;
    xbps)
      xbps-install -S
      ;;
    brew)
      su - "$ORIGINAL_USER" -c "brew update" || true
      ;;
    *)
      log "ERROR" "Unknown package manager: $PACKAGE_MANAGER"
      return 1
      ;;
  esac
}

pkg_install() {
  local packages=("$@")
  log "INFO" "Installing packages: ${packages[*]}"
  
  case "$PACKAGE_MANAGER" in
    apt)
      DEBIAN_FRONTEND=noninteractive apt install -y "${packages[@]}"
      ;;
    yum)
      yum install -y "${packages[@]}"
      ;;
    dnf)
      dnf install -y "${packages[@]}"
      ;;
    zypper)
      zypper install -y "${packages[@]}"
      ;;
    pacman)
      pacman -S --noconfirm "${packages[@]}"
      ;;
    apk)
      apk add "${packages[@]}"
      ;;
    xbps)
      xbps-install -y "${packages[@]}"
      ;;
    brew)
      for package in "${packages[@]}"; do
        su - "$ORIGINAL_USER" -c "brew install $package" || true
      done
      ;;
    *)
      log "ERROR" "Cannot install packages with $PACKAGE_MANAGER"
      return 1
      ;;
  esac
}

# Universal service management
service_start() {
  local service="$1"
  log "INFO" "Starting service: $service"
  
  case "$SERVICE_MANAGER" in
    systemd)
      systemctl start "$service"
      ;;
    sysvinit)
      service "$service" start
      ;;
    openrc)
      rc-service "$service" start
      ;;
    launchctl)
      log "INFO" "Service management on macOS is automatic"
      ;;
    *)
      log "WARN" "Cannot start service $service with $SERVICE_MANAGER"
      ;;
  esac
}

service_enable() {
  local service="$1"
  log "INFO" "Enabling service: $service"
  
  case "$SERVICE_MANAGER" in
    systemd)
      systemctl enable "$service"
      ;;
    openrc)
      rc-update add "$service" boot
      ;;
    sysvinit|launchctl)
      log "INFO" "Service auto-enable not required for $SERVICE_MANAGER"
      ;;
    *)
      log "WARN" "Cannot enable service $service with $SERVICE_MANAGER"
      ;;
  esac
}

# Get appropriate package names for different systems
get_docker_prerequisites() {
  case "$OS_FAMILY" in
    debian)
      echo "ca-certificates curl gnupg lsb-release apt-transport-https"
      ;;
    rhel|fedora)
      echo "curl yum-utils device-mapper-persistent-data lvm2"
      ;;
    arch)
      echo ""  # No prerequisites needed
      ;;
    alpine)
      echo ""  # No prerequisites needed
      ;;
    macos)
      echo ""  # Homebrew handles dependencies
      ;;
    *)
      echo ""
      ;;
  esac
}

get_postgresql_client_package() {
  case "$OS_FAMILY" in
    debian) echo "postgresql-client" ;;
    rhel|fedora) echo "postgresql" ;;
    arch) echo "postgresql" ;;
    alpine) echo "postgresql-client" ;;
    macos) echo "postgresql" ;;
    *) echo "postgresql-client" ;;
  esac
}

# --- DEPENDENCY MANAGEMENT MODULE ---

# Universal Docker installation
install_docker() {
  log "INFO" "Installing Docker using $INSTALL_METHOD method..."
  show_progress 5 10 "Installing Docker..."
  
  # Check if Docker is already installed and working
  if command -v docker &>/dev/null && docker info &>/dev/null; then
    log "SUCCESS" "Docker is already installed and running"
    docker --version
    return 0
  fi
  
  case "$INSTALL_METHOD" in
    official)
      install_docker_official_repo
      ;;
    homebrew)
      install_docker_homebrew
      ;;
    fallback)
      install_docker_distribution_packages
      ;;
    manual)
      log "ERROR" "Manual Docker installation required for $OS_FAMILY"
      print_color "yellow" "Please visit: https://docs.docker.com/get-docker/"
      return 1
      ;;
  esac
  
  configure_docker_post_install
  verify_docker_installation
}

install_docker_official_repo() {
  local prereq_packages
  prereq_packages=$(get_docker_prerequisites)
  
  # Install prerequisites
  if [[ -n "$prereq_packages" ]]; then
    pkg_install $prereq_packages
  fi
  
  case "$OS_FAMILY" in
    debian)
      # Add Docker's official GPG key
      curl -fsSL "https://download.docker.com/linux/$OS_DISTRO/gpg" | \
        gpg --yes --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
      
      # Add repository
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/$OS_DISTRO $(lsb_release -cs) stable" | \
        tee /etc/apt/sources.list.d/docker.list > /dev/null
      
      pkg_update
      pkg_install docker-ce docker-ce-cli containerd.io docker-compose-plugin
      ;;
      
    rhel|fedora)
      # Add Docker repository
      local repo_url="https://download.docker.com/linux/centos/docker-ce.repo"
      [[ "$OS_FAMILY" == "fedora" ]] && repo_url="https://download.docker.com/linux/fedora/docker-ce.repo"

      if [[ "$PACKAGE_MANAGER" == "dnf" ]]; then
        pkg_install dnf-plugins-core
        dnf config-manager --add-repo "$repo_url"
      else
        # yum has config-manager via yum-utils
        $PACKAGE_MANAGER config-manager --add-repo "$repo_url"
      fi
      pkg_install docker-ce docker-ce-cli containerd.io docker-compose-plugin
      ;;
      
    arch)
      pkg_install docker docker-compose
      ;;
      
    alpine)
      pkg_install docker docker-compose
      ;;
  esac
}

install_docker_homebrew() {
  # Check if Homebrew is installed
  if ! su - "$ORIGINAL_USER" -c "command -v brew" &>/dev/null; then
    log "INFO" "Installing Homebrew first..."
    su - "$ORIGINAL_USER" -c '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  fi

  # Install Colima (lightweight headless Docker runtime - no GUI needed) and Docker CLI
  log "INFO" "Installing Colima and Docker CLI..."
  su - "$ORIGINAL_USER" -c "brew install colima docker"

  # Start Colima - this blocks until the Docker daemon is fully ready (no manual steps needed)
  log "INFO" "Starting Colima Docker runtime..."
  su - "$ORIGINAL_USER" -c "colima start"

  # Enable Colima to auto-start on login
  su - "$ORIGINAL_USER" -c "brew services start colima" || true

  # Homebrew installs to /opt/homebrew/bin (Apple Silicon) or /usr/local/bin (Intel).
  # Root's PATH doesn't include these — prepend both so docker/colima are findable.
  export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

  log "SUCCESS" "Colima is running and Docker daemon is ready"
}

install_docker_distribution_packages() {
  log "WARN" "Falling back to distribution packages..."
  
  case "$OS_FAMILY" in
    debian) 
      pkg_install docker.io docker-compose
      ;;
    rhel|fedora) 
      pkg_install docker docker-compose
      ;;
    *) 
      log "ERROR" "No fallback package available for $OS_FAMILY"
      return 1
      ;;
  esac
}

configure_docker_post_install() {
  log "INFO" "Configuring Docker post-installation..."
  
  # Skip service management for macOS
  if [[ "$OS_FAMILY" != "macos" ]]; then
    service_start docker
    service_enable docker
    
    # Add original user to docker group
    if [[ "$ORIGINAL_USER" != "root" ]]; then
      usermod -aG docker "$ORIGINAL_USER"
      log "SUCCESS" "User $ORIGINAL_USER added to docker group"
      log "WARN" "Please log out and back in for group changes to take effect"
    fi
  fi
}

wait_for_docker_macos() {
  local max_attempts=30
  local attempt=0
  
  log "INFO" "Waiting for Docker Desktop to start..."
  while ! docker info &>/dev/null; do
    if [ $attempt -ge $max_attempts ]; then
      log "ERROR" "Docker Desktop did not start within 5 minutes"
      return 1
    fi
    sleep 10
    ((attempt++))
    echo -n "."
  done
  echo
  log "SUCCESS" "Docker Desktop is ready"
}

verify_docker_installation() {
  log "INFO" "Verifying Docker installation..."
  
  # Test Docker daemon
  if ! docker info &>/dev/null; then
    log "ERROR" "Docker is not running or not accessible"
    return 1
  fi
  
  # Test with hello-world
  if docker run --rm hello-world &>/dev/null; then
    log "SUCCESS" "Docker is working correctly"
    docker --version
    return 0
  else
    log "ERROR" "Docker test failed"
    return 1
  fi
}

# PostgreSQL client installation
install_postgresql_client() {
  show_progress 6 10 "Installing PostgreSQL client..."
  
  local pg_package
  pg_package=$(get_postgresql_client_package)
  
  if command -v psql &>/dev/null; then
    log "SUCCESS" "PostgreSQL client is already installed"
    psql --version
  else
    log "INFO" "Installing PostgreSQL client..."
    pkg_install "$pg_package"
    
    if command -v psql &>/dev/null; then
      log "SUCCESS" "PostgreSQL client installed successfully"
      psql --version
    else
      log "ERROR" "PostgreSQL client installation failed"
      return 1
    fi
  fi
}

# Main dependency installation orchestrator
install_all_dependencies() {
  log "INFO" "Installing system dependencies..."
  show_progress 4 10 "Preparing dependency installation..."
  
  # Update package lists
  pkg_update
  
  # Install Docker
  install_docker
  
  # Install PostgreSQL client
  install_postgresql_client
  
  show_progress 7 10 "All dependencies installed successfully"
  log "SUCCESS" "All system dependencies are ready"
}

# --- CONFIGURATION MANAGEMENT MODULE ---

# Fetch latest PayRam version from Docker Hub
fetch_latest_payram_version() {
  local arch latest_version all_tags
  arch=$(uname -m)

  if command -v curl >/dev/null 2>&1; then
    all_tags=$(curl -s --connect-timeout 5 --max-time 10 \
      "https://registry.hub.docker.com/v2/repositories/payramapp/payram/tags/?page_size=100" 2>/dev/null \
      | grep -o '"name"[[:space:]]*:[[:space:]]*"[^"]*"' \
      | sed 's/.*"\([^"]*\)".*/\1/')

    if [[ "$arch" == "arm64" || "$arch" == "aarch64" ]]; then
      # arm64: strip -arm64, sort numerically (portable), re-append suffix
      local base
      base=$(echo "$all_tags" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+-arm64$' \
        | sed 's/-arm64$//' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -1)
      [[ -n "$base" ]] && latest_version="${base}-arm64" || latest_version="latest-arm64"
    else
      # amd64: sort numerically (portable)
      latest_version=$(echo "$all_tags" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -1)
      [[ -z "$latest_version" ]] && latest_version="latest"
    fi
  else
    [[ "$arch" == "arm64" || "$arch" == "aarch64" ]] && latest_version="latest-arm64" || latest_version="latest"
  fi

  echo "$latest_version"
}

# Configuration defaults
set_configuration_defaults() {
  DEFAULT_IMAGE_TAG=$(fetch_latest_payram_version)
  NETWORK_TYPE="mainnet"
  SERVER="PRODUCTION"
  IMAGE_TAG=""
  # POSTGRES_SSLMODE is chosen with the database (configure_external_database,
  # configure_internal_database) or loaded from config.env; it is an optional
  # container setting, so this run's environment can set it (see below).
  SSL_CERT_PATH=""
  SSL_MODE=""
  DOMAIN_NAME=""
  AES_KEY=""
  : "${NETWORK_CHOICE:=}"
}

# Initialize defaults early
set_configuration_defaults

# Dynamic directory paths based on original user
set_payram_directories() {
  if [[ "$ORIGINAL_USER" == "root" ]]; then
    PAYRAM_HOME="/root"
  else
    PAYRAM_HOME="$ORIGINAL_HOME"
  fi
  
  PAYRAM_INFO_DIR="$PAYRAM_HOME/.payraminfo"
  PAYRAM_CORE_DIR="$PAYRAM_HOME/.payram-core"
  
  log "INFO" "PayRam directories:"
  log "INFO" "  Home: $PAYRAM_HOME"
  log "INFO" "  Config: $PAYRAM_INFO_DIR"  
  log "INFO" "  Data: $PAYRAM_CORE_DIR"
}

# The same, and fails when the person does not go on with too little disk space.
get_payram_directories() {
  set_payram_directories
  check_disk_space_requirements
}

# Check disk space requirements with user choice
check_disk_space_requirements() {
  local minimum_space_gb=5
  local recommended_space_gb=10
  local minimum_space_kb=$((minimum_space_gb * 1024 * 1024))
  local recommended_space_kb=$((recommended_space_gb * 1024 * 1024))
  
  log "INFO" "Checking disk space requirements..."
  
  # Get available space in KB for the target directory
  local available_space_kb
  if command -v df >/dev/null 2>&1; then
    # Try different approaches to get disk space
    available_space_kb=$(df "$PAYRAM_HOME" 2>/dev/null | awk 'NR==2 {print $4}')
    if [[ -z "$available_space_kb" || "$available_space_kb" == "0" ]]; then
      # Fallback to root filesystem if PAYRAM_HOME fails
      available_space_kb=$(df / 2>/dev/null | awk 'NR==2 {print $4}')
    fi
    if [[ -z "$available_space_kb" ]]; then
      available_space_kb=0
    fi
    local available_space_gb=$((available_space_kb / 1024 / 1024))
    
    echo
    print_color "blue" "💾 Disk Space Requirements:"
    print_color "gray" "  • Minimum: ${minimum_space_gb}GB required"
    print_color "gray" "  • Recommended: ${recommended_space_gb}GB for optimal performance"
    print_color "gray" "  • Available: ${available_space_gb}GB"
    
    if [[ $available_space_kb -lt $minimum_space_kb ]]; then
      print_color "red" "  ❌ Insufficient disk space!"
      echo
      print_color "red" "❌ CRITICAL: You have ${available_space_gb}GB available, but ${minimum_space_gb}GB minimum is required."
      print_color "yellow" "   PayRam requires space for:"
      print_color "gray" "   • Docker images and containers (~3GB)"
      print_color "gray" "   • Database storage (~1GB)"
      print_color "gray" "   • Logs and temporary files (~1GB)"
      echo
      print_color "blue" "💡 Note: You can increase disk space after installation if needed."
      echo
      if [[ "${UNATTENDED:-false}" == true ]]; then return 1; fi
      
      while true; do
        print_color "yellow" "Do you want to continue anyway? (y/N): "
        read -r response
        case $response in
          [Yy]|[Yy][Ee][Ss])
            print_color "yellow" "⚠️  Proceeding with insufficient disk space - installation may fail..."
            echo
            return 0
            ;;
          [Nn]|[Nn][Oo]|"")
            print_color "red" "Installation cancelled. Please free up disk space and try again."
            echo
            print_color "blue" "💡 Tips to free up space:"
            print_color "gray" "   • Remove unused Docker images: docker system prune -a"
            print_color "gray" "   • Clean package cache: sudo apt clean (Ubuntu/Debian)"
            print_color "gray" "   • Remove old log files: sudo journalctl --vacuum-time=7d"
            print_color "gray" "   • Use a different installation directory with more space"
            echo
            return 1
            ;;
          *)
            print_color "red" "Please answer 'y' for yes or 'n' for no."
            ;;
        esac
      done
    elif [[ $available_space_kb -lt $recommended_space_kb ]]; then
      print_color "yellow" "  ⚠️  Limited disk space available"
      echo
      print_color "yellow" "⚠️  WARNING: You have ${available_space_gb}GB available. ${recommended_space_gb}GB is recommended for optimal performance."
      print_color "yellow" "   With ${available_space_gb}GB you may experience:"
      print_color "gray" "   • Slower performance during heavy usage"
      print_color "gray" "   • Limited log retention"
      print_color "gray" "   • Potential space issues with large transactions"
      echo
      print_color "blue" "💡 Note: Installation will proceed but monitor disk usage closely."
      print_color "yellow" "⚠️  Continuing with limited disk space..."
      echo
      return 0
    else
      print_color "green" "  ✅ Sufficient disk space available"
    fi
    echo
  else
    print_color "yellow" "⚠️  Could not check disk space. Ensure ${minimum_space_gb}GB minimum (${recommended_space_gb}GB recommended) available"
    echo
  fi
  
  return 0
}

# Non-interactive disk space check for validation purposes
check_disk_space_requirements_silent() {
  local minimum_space_gb=5
  local minimum_space_kb=$((minimum_space_gb * 1024 * 1024))
  
  # Get available space in KB for the target directory
  local available_space_kb
  if command -v df >/dev/null 2>&1; then
    # Try different approaches to get disk space
    available_space_kb=$(df "$PAYRAM_HOME" 2>/dev/null | awk 'NR==2 {print $4}')
    if [[ -z "$available_space_kb" || "$available_space_kb" == "0" ]]; then
      # Fallback to root filesystem if PAYRAM_HOME fails
      available_space_kb=$(df / 2>/dev/null | awk 'NR==2 {print $4}')
    fi
    if [[ -z "$available_space_kb" ]]; then
      available_space_kb=0
    fi
    
    if [[ $available_space_kb -lt $minimum_space_kb ]]; then
      return 1  # Insufficient space
    else
      return 0  # Sufficient space
    fi
  else
    return 0  # Can't check, assume OK
  fi
}

# Portable TCP connectivity check: nc if available, bash /dev/tcp fallback
tcp_check() {
  local host="$1" port="$2" timeout="${3:-5}"
  if command -v nc >/dev/null 2>&1; then
    nc -z -w"$timeout" "$host" "$port" >/dev/null 2>&1
  elif command -v curl >/dev/null 2>&1; then
    # curl telnet:// is curl's own built-in TCP probe — does NOT need the telnet command
    curl -s --connect-timeout "$timeout" --max-time "$timeout" \
      "telnet://$host:$port" >/dev/null 2>&1
  else
    return 1
  fi
}

# Return 0 if the given host port is free, 1 if something is already
# listening on it. Used by the install-time port prompt so the operator
# can only map a port that is actually available.
#   macOS: nc attempts a real TCP connection — catches OS listeners,
#          Colima SSH tunnels, and existing containers alike (lsof/docker
#          ps miss these because Colima uses per-user SSH tunnels root
#          can't see and the Docker socket isn't at /var/run/docker.sock).
#   Linux: ss, falling back to netstat. If neither exists we can't tell,
#          so we assume free (return 0) rather than block the install.
is_port_free() {
  local port="$1"

  if [[ "$OS_FAMILY" == "macos" ]]; then
    nc -z -w1 127.0.0.1 "$port" >/dev/null 2>&1 && return 1
    return 0
  fi

  local check_cmd=()
  if command -v ss >/dev/null 2>&1; then
    check_cmd=(ss -tuln)
  elif command -v netstat >/dev/null 2>&1; then
    check_cmd=(netstat -tuln)
  else
    return 0
  fi

  if "${check_cmd[@]}" 2>/dev/null | grep -E ":$port[[:space:]]|:$port$" >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

# Enhanced database configuration with better UX
configure_database() {
  show_progress 8 10 "Configuring database connection..."
  
  echo
  print_color "bold" "📊 Database Configuration"
  echo
  print_color "yellow" "PayRam stores business data in PostgreSQL:"
  print_color "gray" "  • 📈 Transaction history and status"
  print_color "gray" "  • ⚙️  System configurations and settings"
  print_color "gray" "  • 👥 Merchant accounts and API credentials"
  print_color "gray" "  • 📊 Analytics and reporting data"
  echo
  print_color "green" "� Security: Private keys are NOT stored in database"
  print_color "gray" "  • Cold wallet keys: Never on server"
  print_color "gray" "  • Deposit keys: Not stored, smart sweep used"
  print_color "gray" "  • Hot wallet keys: Encrypted separately with AES-256 (key in the keys folder)"
  echo
  
  print_color "blue" "1) External PostgreSQL Database (Recommended for Production)"
  print_color "gray" "   • Your database runs on a separate server or cloud service"
  print_color "gray" "   • Better uptime, professional backups, and easy scaling"
  print_color "gray" "   • Ideal for live businesses and production environments"
  print_color "gray" "   • Requires: Existing PostgreSQL server with credentials"
  echo
  
  print_color "blue" "2) Containerized PostgreSQL (Quick Setup for Development)"
  print_color "gray" "   • Database runs inside a Docker container on this server"
  print_color "gray" "   • Fast setup with automatic configuration"
  print_color "gray" "   • ⚠️  Risk: Container loss = data loss (backup regularly!)"
  print_color "gray" "   • Best for: Testing, development, and small-scale usage"
  echo
  
  if [[ "$UNATTENDED" == true ]]; then
    if ! is_loopback_host "${POSTGRES_HOST:-localhost}"; then
      use_database_from_environment
    else
      configure_internal_database
    fi
    return
  fi

  while true; do
    read -e -p "Select option (1-2): " choice
    case $choice in
      1)
        configure_external_database
        break
        ;;
      2)
        configure_internal_database
        break
        ;;
      *)
        print_color "red" "Invalid option. Please select 1 or 2."
        ;;
    esac
  done
}

# --unattended with POSTGRES_HOST set: the external database named by the environment.
use_database_from_environment() {
  local name
  for name in POSTGRES_DATABASE POSTGRES_USERNAME POSTGRES_PASSWORD; do
    if [[ -z "${!name:-}" ]]; then
      log "ERROR" "POSTGRES_HOST is set, so $name must be set too"
      exit 1
    fi
  done
  DB_HOST="$POSTGRES_HOST"
  DB_PORT="${POSTGRES_PORT:-5432}"
  DB_NAME="$POSTGRES_DATABASE"
  DB_USER="$POSTGRES_USERNAME"
  DB_PASSWORD="$POSTGRES_PASSWORD"
  if ! select_database_tls; then
    log "ERROR" "Cannot connect to the database at $DB_HOST:$DB_PORT: ${DB_TEST_ERROR:-no answer}"
    exit 1
  fi
}

configure_external_database() {
  echo
  print_color "bold" "🔗 External PostgreSQL Configuration"
  print_color "yellow" "You'll need an existing PostgreSQL database with:"
  print_color "gray" "  • Database server accessible from this machine"
  print_color "gray" "  • Database user with CREATE, INSERT, UPDATE, DELETE permissions"
  print_color "gray" "  • Network connectivity (check firewalls if connection fails)"
  echo
  
  while true; do
    read -e -p "Database Host [localhost]: " DB_HOST
    DB_HOST=${DB_HOST:-localhost}
    
    read -e -p "Database Port [5432]: " DB_PORT
    DB_PORT=${DB_PORT:-5432}
    
    read -e -p "Database Name: " DB_NAME
    while [[ -z "$DB_NAME" ]]; do
      print_color "red" "Database name cannot be empty"
      read -e -p "Database Name: " DB_NAME
    done
    
    read -e -p "Database Username: " DB_USER
    while [[ -z "$DB_USER" ]]; do
      print_color "red" "Database username cannot be empty"
      read -e -p "Database Username: " DB_USER
    done
    
    read -s -p "Database Password: " DB_PASSWORD
    echo
    while [[ -z "$DB_PASSWORD" ]]; do
      print_color "red" "Database password cannot be empty"
      read -s -p "Database Password: " DB_PASSWORD
      echo
    done

    print_color "blue" "🔍 Testing database connection..."
    if select_database_tls; then
      print_color "green" "✅ Database connection successful!"
      print_color "gray" "PayRam will be able to connect to your database"
      break
    else
      print_color "red" "❌ Database connection failed"
      print_color "yellow" "Common issues:"
      print_color "gray" "  • Check if PostgreSQL is running on the host"
      print_color "gray" "  • Verify database name exists"
      print_color "gray" "  • Confirm username/password are correct"
      print_color "gray" "  • Check firewall settings (port $DB_PORT)"
      if [[ -n "${DB_TEST_ERROR:-}" ]]; then
        print_color "gray" "  • PostgreSQL said: $DB_TEST_ERROR"
      fi
      if [[ -n "${INVOKED_POSTGRES_SSLMODE:-}" ]]; then
        print_color "gray" "  • You set POSTGRES_SSLMODE=$INVOKED_POSTGRES_SSLMODE: the server must accept it (unset it to let the installer choose)"
      fi
      echo
      read -e -p "Would you like to try again? (y/N): " retry
      [[ ! "$retry" =~ ^[Yy]$ ]] && exit 1
    fi
  done
}

# --- EXTERNAL DATABASE TLS ---
# The connection to an external database is encrypted by default (require) and
# never falls back to plain text. verify-full also checks the server's
# certificate and host name: against the database's CA certificate when the
# operator gives one, else against the system's trusted CAs (a public CA).
# The CA certificate is kept in the data folder, which every update keeps:
#   $PAYRAM_CORE_DIR/tls/db-ca.crt   (the container reads /root/payram/tls/db-ca.crt)
# payram-core's connection (sslrootcert), this script's pg_dump and the
# updater's pg_dump all use it. It is public: root, 0644 (folder 0755).
DATABASE_CA_REL="tls/db-ca.crt"
DATABASE_SSLMODES="disable allow prefer require verify-ca verify-full"

database_ca_file() { printf '%s' "$PAYRAM_CORE_DIR/$DATABASE_CA_REL"; }

# True when MODE can send the connection in plain text (disable never
# encrypts; allow and prefer fall back to plain text when TLS is not offered).
sslmode_allows_plaintext() {
  case "${1:-}" in
    ""|disable|allow|prefer) return 0 ;;
  esac
  return 1
}

# select_database_tls: chooses the TLS mode of a new external database without
# asking, by connecting with the strongest one first:
#   - POSTGRES_SSLMODE given to this run (advanced): used as given, never weakened;
#   - the CA certificate at tls/db-ca.crt in the data folder: verify-full, else
#     verify-ca (the certificate is signed by that CA but issued to another
#     name). Both fail closed if the file later goes. A file that does not match
#     the server at all is an error, never a silent step down to plain text;
#   - otherwise: require (always encrypted), and prefer only when libpq says the
#     server offers no TLS at all, with a warning and the way to fix it. Any
#     other failure (login, network) is reported, not taken as "no TLS".
# Returns 1 when nothing connects, with POSTGRES_SSLMODE at the first mode tried.
select_database_tls() {
  local mode ca
  ca="$(database_ca_file)"
  if [[ ( -e "$ca" || -L "$ca" ) ]] && ! usable_database_ca; then
    # PayRam would refuse to connect with it (or ignore a link): say so now.
    print_color "red" "❌ $ca is not a usable CA certificate: it must be one PEM file of its own (not a link)."
    print_color "gray" "   Replace it with your provider's CA certificate, or remove it."
    POSTGRES_SSLMODE="${INVOKED_POSTGRES_SSLMODE:-require}"
    return 1
  fi
  if [[ -n "${INVOKED_POSTGRES_SSLMODE:-}" ]]; then
    POSTGRES_SSLMODE="$INVOKED_POSTGRES_SSLMODE"
    test_postgres_connection && { report_database_tls; return 0; }
    return 1
  fi
  if usable_database_ca; then
    for mode in verify-full verify-ca; do
      POSTGRES_SSLMODE="$mode"
      test_postgres_connection && { report_database_tls; return 0; }
    done
    # Does the server answer without the file? (libpq checks a CA file even
    # under prefer, so the probe leaves it out.)
    POSTGRES_SSLMODE="require"
    if SKIP_DATABASE_CA=true test_postgres_connection; then
      print_color "red" "❌ The CA certificate at $ca does not match your database's certificate."
      print_color "gray" "   Replace it with your provider's CA certificate (PEM), or remove it to connect encrypted without it."
    fi
    POSTGRES_SSLMODE="verify-full"
    return 1
  fi
  POSTGRES_SSLMODE="require"
  test_postgres_connection && { report_database_tls; return 0; }
  if server_lacks_tls; then
    POSTGRES_SSLMODE="prefer"
    test_postgres_connection && { report_database_tls; return 0; }
  fi
  POSTGRES_SSLMODE="require"
  return 1
}

# True when the data folder holds a CA certificate PayRam can use: a regular
# file with one name (start-up refuses links), in PEM. Without openssl on this
# host, the PEM header is checked instead.
usable_database_ca() {
  local ca
  ca="$(database_ca_file)"
  [[ -f "$ca" && ! -L "$ca" && ! -L "$(dirname "$ca")" ]] || return 1
  [[ -n "$(find "$ca" -maxdepth 0 -type f -links 1 2>/dev/null)" ]] || return 1
  if command -v openssl >/dev/null 2>&1; then
    openssl x509 -in "$ca" -noout >/dev/null 2>&1
  else
    grep -q -- '-----BEGIN CERTIFICATE-----' "$ca"
  fi
}

# PayRam's own user must be able to read the file; root always can.
everyone_can_read_database_ca() {
  local ca
  ca="$(database_ca_file)"
  [[ -n "$(find "$ca" -maxdepth 0 -perm -004 2>/dev/null)" && -n "$(find "$(dirname "$ca")" -maxdepth 0 -perm -001 2>/dev/null)" ]]
}

# One line on what the chosen mode protects, and the next step when it is not
# the strongest.
report_database_tls() {
  case "$POSTGRES_SSLMODE" in
    verify-full)
      print_color "green" "🔒 Encrypted, and the server's certificate and name are verified (verify-full)" ;;
    verify-ca)
      if [[ -z "${INVOKED_POSTGRES_SSLMODE:-}" ]]; then
        print_color "yellow" "🔒 Encrypted, and the server's certificate is signed by your CA (verify-ca), but it is not issued to $DB_HOST: connect with the host name on the certificate for full verification"
      else
        print_color "green" "🔒 Encrypted, and the server's certificate is verified (verify-ca)"
      fi ;;
    require)
      print_color "green" "🔒 Encrypted, never plain text (require)"
      print_color "gray" "   To also verify the server, save your provider's CA certificate as $(database_ca_file) and run this installer with --update" ;;
    *)
      if [[ -z "${INVOKED_POSTGRES_SSLMODE:-}" ]]; then
        print_color "yellow" "⚠️  Your database does not offer TLS, so the connection is not encrypted ($POSTGRES_SSLMODE)."
        print_color "gray" "   Turn on TLS (SSL) at your database, then run this installer with --update and POSTGRES_SSLMODE=require."
      else
        print_color "yellow" "⚠️  With POSTGRES_SSLMODE=$POSTGRES_SSLMODE the connection can be unencrypted."
      fi ;;
  esac
}

# --- UPDATER BACKUPS OF AN EXTERNAL DATABASE ---
# Every updater (v0.2.3 and later) runs pg_dump on this host with its own
# environment, which it reads from /etc/payram/updater.env (systemd
# EnvironmentFile, macOS launcher). One PGSSLROOTCERT line there makes an
# updater of any version check the database the way PayRam does: with the data
# folder's CA certificate, or for verify-ca/verify-full the system's CAs. This
# script keeps that one line (marked) in step on every run; a PGSSLROOTCERT the
# operator wrote there is left alone.
UPDATER_ENV_FILE="${UPDATER_ENV_FILE:-/etc/payram/updater.env}"
UPDATER_CA_MARKER="# Database CA for the updater's backups (kept in step by setup_payram.sh)"

# The trust root the host's PostgreSQL tools need for this install, or nothing.
host_database_ca_root() {
  local line
  database_is_bundled && return 0
  # PayRam has a CA setting of its own: the updater finds that file by itself,
  # and a line here would point it at another one.
  [[ -n "${PGSSLROOTCERT:-}" ]] && return 0
  while IFS= read -r line; do
    case "$line" in PGSSLROOTCERT=*) printf '%s' "${line#PGSSLROOTCERT=}" ;; esac
  done < <(host_database_tls_env)
}

# Restart the updater service so it reads its environment again (only when it runs).
restart_updater_for_env() {
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet payram-updater 2>/dev/null; then
    systemctl restart payram-updater
  elif launchctl print system/com.payram.updater >/dev/null 2>&1; then
    # Loaded (an updater the operator unloaded stays off). Stops and starts it
    # in one step, so the old process has let go of its port.
    launchctl kickstart -k system/com.payram.updater
  fi
}

sync_updater_database_ca() {
  local want current="" managed=false line prev="" tmp
  [[ -f "$UPDATER_ENV_FILE" ]] || return 0
  want="$(host_database_ca_root)"
  if [[ "$want" == *'"'* || "$want" == *'$'* || "$want" == *'`'* || "$want" == *'\'* || "$want" == *$'\n'* ]]; then
    log "WARN" "The database CA path $want cannot be written to $UPDATER_ENV_FILE; the updater's backups use its default"
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?PGSSLROOTCERT[[:space:]]*= ]]; then
      if [[ "$prev" == "$UPDATER_CA_MARKER" && "$line" == PGSSLROOTCERT=* ]]; then
        managed=true
        current="${line#PGSSLROOTCERT=}"; current="${current%\"}"; current="${current#\"}"
      else
        log "INFO" "$UPDATER_ENV_FILE sets its own PGSSLROOTCERT; leaving it as it is"
        return 0
      fi
    fi
    prev="$line"
  done < "$UPDATER_ENV_FILE"
  [[ "$current" == "$want" && ( -n "$want" || "$managed" == false ) ]] && return 0
  tmp="$(mktemp "$UPDATER_ENV_FILE.XXXXXX")" || return 0
  awk -v marker="$UPDATER_CA_MARKER" '
    $0 == marker { skip = 1; next }
    skip && /^PGSSLROOTCERT=/ { skip = 0; next }
    { skip = 0; print }' "$UPDATER_ENV_FILE" > "$tmp"
  # awk ends the last line with a newline, so the added line never joins it.
  if [[ -n "$want" ]]; then
    printf '%s\nPGSSLROOTCERT="%s"\n' "$UPDATER_CA_MARKER" "$want" >> "$tmp"
  fi
  chmod 0600 "$tmp" && mv -f "$tmp" "$UPDATER_ENV_FILE" || { rm -f "$tmp"; return 0; }
  if [[ -n "$want" ]]; then
    log "INFO" "The updater's backups now check the database with $want ($UPDATER_ENV_FILE)"
  else
    log "INFO" "Removed the database CA line from $UPDATER_ENV_FILE (no longer needed)"
  fi
  restart_updater_for_env || log "WARN" "Restart the PayRam Updater so its backups use the new setting"
}

# host_database_tls_env: the PGSSLMODE/PGSSLROOTCERT assignments (one per line)
# for a PostgreSQL client run on this host against the external database: the
# data folder's CA certificate, else, for verify-ca/verify-full, the system's CA bundle
# (the same CAs payram-core trusts then; a file path works with every libpq,
# where "system" needs libpq 16 or newer).
host_database_tls_env() {
  local ca bundle mode="${POSTGRES_SSLMODE:-prefer}"
  printf 'PGSSLMODE=%s\n' "$mode"
  # Under disable, allow and prefer PayRam never verifies: no trust root then
  # (libpq would verify against one, and fall back to plain text on a mismatch).
  sslmode_allows_plaintext "$mode" && return 0
  ca="$(database_ca_file)"
  if [[ -f "$ca" && ! -L "$ca" && "${SKIP_DATABASE_CA:-}" != true ]]; then
    printf 'PGSSLROOTCERT=%s\n' "$ca"
  elif [[ "$mode" == verify-* ]]; then
    bundle="$(system_ca_bundle)"
    [[ -n "$bundle" ]] && printf 'PGSSLROOTCERT=%s\n' "$bundle"
  fi
  return 0
}

# The file of trusted CAs on this host (Debian/Ubuntu/Alpine, RHEL/Fedora,
# openSUSE, macOS), or SSL_CERT_FILE when it names one.
system_ca_bundle() {
  local bundle
  for bundle in "${SSL_CERT_FILE:-}" /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt \
      /etc/ssl/ca-bundle.pem /var/lib/ca-certificates/ca-bundle.pem /etc/ssl/cert.pem; do
    if [[ -n "$bundle" && -f "$bundle" ]]; then printf '%s' "$bundle"; return 0; fi
  done
}

# warn_database_tls: one warning, with the one-line fix, when an external
# database's connection can be unencrypted. The bundled database is reached
# over the container's loopback only.
warn_database_tls() {
  database_is_bundled && return 0
  sslmode_allows_plaintext "${POSTGRES_SSLMODE:-}" || return 0
  log "WARN" "The connection to your database ($DB_HOST) can be unencrypted (POSTGRES_SSLMODE=${POSTGRES_SSLMODE:-disable}): passwords and payment data may cross the network in plain text."
  print_color "yellow" "   To encrypt it (no plain-text fallback), run:"
  print_color "gray" "   sudo env POSTGRES_SSLMODE=require bash -c 'bash <(curl -fsSL $PAYRAM_REMOTE_URL) --update'"
  print_color "gray" "   For verify-full, first copy your database's CA certificate to $(database_ca_file)"
}

# database_probe MODE [without-ca]: can PayRam reach its external database
# with MODE (and the data folder's CA certificate, for a mode that verifies)?
# Asked inside the running PayRam container when there is one: it reaches the
# database by definition. psql, so not the last word: see
# check_database_with_new_image. Else from this host.
CONTAINER_DATABASE_CA="/root/payram/$DATABASE_CA_REL"
database_probe() {
  local mode="$1" skip="${2:-}" ca_args=()
  if payram_container_running; then
    # A CA file of the container's own wins in PayRam too.
    if ! sslmode_allows_plaintext "$mode" && [[ -z "$(detect_container_env_value PGSSLROOTCERT)" ]]; then
      if [[ "$skip" != without-ca ]] && usable_database_ca; then
        ca_args=(-e "PGSSLROOTCERT=$CONTAINER_DATABASE_CA")
      elif [[ "$mode" == verify-* ]]; then
        ca_args=(-e "PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt")
      fi
    fi
    # shellcheck disable=SC2016
    # With the login the new container gets, which config.env holds.
    POSTGRES_PASSWORD="$DB_PASSWORD" docker exec -e "PGSSLMODE=$mode" ${ca_args[@]+"${ca_args[@]}"} \
      -e "POSTGRES_HOST=$DB_HOST" -e "POSTGRES_PORT=${DB_PORT:-5432}" -e "POSTGRES_USERNAME=$DB_USER" -e "POSTGRES_DATABASE=$DB_NAME" -e POSTGRES_PASSWORD payram sh -c \
      'PGPASSWORD="$POSTGRES_PASSWORD" exec psql -X -h "$POSTGRES_HOST" -p "${POSTGRES_PORT:-5432}" -U "$POSTGRES_USERNAME" -d "$POSTGRES_DATABASE" -c "\q"' \
      >/dev/null 2>&1
    return
  fi
  if [[ "$skip" == without-ca ]]; then
    POSTGRES_SSLMODE="$mode" SKIP_DATABASE_CA=true test_postgres_connection
  else
    POSTGRES_SSLMODE="$mode" test_postgres_connection
  fi
}

# check_database_tls_before_update: an update must not leave PayRam unable to
# reach its external database, nor weaken its encryption unasked.
#   - A mode that verifies or requires TLS in the running container is never
#     replaced by one that allows plain text, unless POSTGRES_SSLMODE was given
#     to this run.
#   - When the TLS settings PayRam will start with differ from the running
#     container's (a new mode, or a CA file in the data folder), they are tried
#     first (inside the container when it runs). If they fail where the current
#     ones work, or the CA file is not usable, the update stops before anything
#     is changed. If neither works from here, it cannot judge and goes on.
check_database_tls_before_update() {
  local wanted current ca
  database_is_bundled && return 0
  wanted="${POSTGRES_SSLMODE:-prefer}"
  current="$(detect_container_env_value POSTGRES_SSLMODE)"
  ca="$(database_ca_file)"
  if [[ -n "$current" && -z "${INVOKED_POSTGRES_SSLMODE:-}" ]] \
      && ! sslmode_allows_plaintext "$current" && sslmode_allows_plaintext "$wanted"; then
    log "WARN" "config.env says POSTGRES_SSLMODE=$wanted, but PayRam runs with $current; keeping $current (to change it, run this with POSTGRES_SSLMODE set)"
    POSTGRES_SSLMODE="$current"
    wanted="$current"
  fi
  if [[ "$wanted" == "${current:-prefer}" ]] && { sslmode_allows_plaintext "$wanted" || [[ ! -e "$ca" && ! -L "$ca" ]]; }; then
    return 0
  fi
  if ! sslmode_allows_plaintext "$wanted" && [[ ( -e "$ca" || -L "$ca" ) ]] && ! usable_database_ca; then
    log "ERROR" "$ca is not a usable CA certificate (one PEM file of its own, not a link): PayRam would not reach your database with it. Replace it with your provider's CA certificate or remove it, then run this again. Nothing was changed."
    return 1
  fi
  if ! sslmode_allows_plaintext "$wanted" && [[ -e "$ca" ]] && ! everyone_can_read_database_ca; then
    log "ERROR" "PayRam does not run as root and cannot read $ca. Run this, then try again: sudo chmod 755 $(dirname "$ca") && sudo chmod 644 $ca. Nothing was changed."
    return 1
  fi
  if database_probe "$wanted"; then
    return 0
  fi
  if database_probe "${current:-prefer}" without-ca; then
    if [[ -e "$ca" ]] && ! sslmode_allows_plaintext "$wanted"; then
      log "ERROR" "Your database refuses POSTGRES_SSLMODE=$wanted with the CA certificate $ca (it works as it is now). Check that the file is your provider's CA certificate and that $DB_HOST is the name on the server's certificate, or remove the file. Nothing was changed."
    else
      log "ERROR" "Your database refuses POSTGRES_SSLMODE=$wanted (it works as it is now, with ${current:-prefer}): turn on TLS (SSL) at the database first. Nothing was changed."
    fi
    return 1
  fi
  log "WARN" "Could not reach your database to check its TLS settings; PayRam will use POSTGRES_SSLMODE=$wanted"
  return 0
}

# The bundled database has no TLS (it is reached over the container's
# loopback): a mode that requires TLS would stop PayRam from starting.
check_bundled_database_sslmode() {
  database_is_bundled || return 0
  case "${POSTGRES_SSLMODE:-}" in
    require|verify-ca|verify-full)
      log "ERROR" "POSTGRES_SSLMODE=$POSTGRES_SSLMODE needs TLS, which the bundled database does not use (it is reached inside the container only). Use it with an external database."
      return 1 ;;
  esac
  return 0
}

configure_internal_database() {
  echo
  print_color "bold" "🐳 Containerized PostgreSQL Setup"
  print_color "green" "✅ Quick automatic configuration selected"
  echo
  print_color "blue" "📊 Storage Configuration:"
  print_color "gray" "  • PostgreSQL runs in Docker container"
  print_color "gray" "  • Data stored in: $PAYRAM_HOME/.payram-core/db/postgres/"
  print_color "gray" "  • Initial size: ~500MB, grows with transaction volume"
  print_color "gray" "  • Logs stored in: $PAYRAM_HOME/.payram-core/log/"
  print_color "gray" "  • The database login is created and managed by PayRam inside the container"
  print_color "gray" "    (v3.14 and newer: a random password in the keys folder)"
  print_color "gray" "  • Container name: payram (includes database)"
  echo
  
  print_color "yellow" "🔐 Hot Wallet Key Storage:"
  print_color "gray" "  • Hot wallet private keys stored in database (encrypted)"
  print_color "gray" "  • Encryption: AES-256 with the key stored separately, in the keys folder"
  print_color "gray" "    ($PAYRAM_CORE_DIR/keys, keep it backed up)"
  print_color "gray" "  • Database backup + keys folder backup both required"
  echo
  
  print_color "yellow" "⚠️  Important for Production:"
  print_color "red" "  • Regular backups are YOUR responsibility"
  print_color "red" "  • Container removal = complete data loss"
  print_color "red" "  • Backup BOTH the database AND the keys folder (install key)"
  print_color "red" "  • Consider external database for critical operations"
  echo
  
  print_color "blue" "💾 Complete Backup Strategy:"
  print_color "gray" "  # 1. Database backup"
  print_database_backup_hint backup.sql
  print_color "gray" "  # 2. Keys folder backup (CRITICAL: holds the install key)"
  print_color "gray" "  sudo tar -czf payram-keys-backup.tar.gz -C $PAYRAM_CORE_DIR keys"
  print_color "gray" "  # 3. Configuration backup"
  print_color "gray" "  cp ~/.payraminfo/config.env config-backup.env"
  echo
  
  DB_HOST="localhost"
  DB_PORT="5432"
  DB_NAME="payram"
  DB_USER="payram"
  DB_PASSWORD="payram123"
  # Unchanged for the bundled database: prefer, reached over the loopback.
  POSTGRES_SSLMODE="${INVOKED_POSTGRES_SSLMODE:-prefer}"
  check_bundled_database_sslmode || exit 1
  
  print_color "green" "✅ Internal database configured successfully"
}

# Enhanced SSL configuration
configure_ssl() {
  show_progress 9 10 "Configuring SSL certificates..."

  # SSL is not supported on macOS — skip entirely
  if [[ "$(uname -s)" == "Darwin" ]]; then
    print_color "yellow" "⚠️  SSL configuration is not supported on macOS — skipping."
    print_color "gray" "   PayRam will run on HTTP (port 80) for local testing."
    SSL_CERT_PATH=""
    return 0
  fi
  if [[ "$UNATTENDED" == true ]]; then
    log "INFO" "Starting on HTTP (port 80). Add a certificate later: run this script without options and choose 5"
    SSL_CERT_PATH=""
    return 0
  fi

  echo
  print_color "bold" "🔒 SSL Certificate Setup"
  print_color "yellow" "HTTPS is essential for PayRam's security - it protects:"
  print_color "gray" "  • API communications and payment data"
  print_color "gray" "  • Dashboard access and authentication"
  print_color "gray" "  • Customer payment pages and transactions"
  echo

  print_color "blue" "1) Let's Encrypt - Auto-Generate Free SSL (2 minutes)"
  print_color "gray" "   • Automatic certificate generation and installation"
  print_color "gray" "   • Free SSL certificates trusted by all browsers"
  print_color "gray" "   • Auto-renewal every 90 days (with cron job)"
  print_color "gray" "   • Requires: Domain name pointing to this server"
  echo

  print_color "blue" "2) Custom Certificates - Use Your Own SSL"
  print_color "gray" "   • Provide the domain name your certificates are for"
  print_color "gray" "   • Place fullchain.pem + privkey.pem in /etc/letsencrypt/live/<domain>/"
  print_color "gray" "   • PayRam will verify the files before proceeding"
  echo

  print_color "blue" "3) No SSL for now — I'll configure it later"
  print_color "gray" "   • PayRam starts on HTTP (port 80) immediately"
  print_color "gray" "   • No domain or certificate needed to get started"
  print_color "gray" "   • You can add SSL certificates anytime when ready"
  echo

  while true; do
    read -e -p "Select option (1-3): " choice
    case $choice in
      1)
        configure_ssl_letsencrypt
        break
        ;;
      2)
        configure_ssl_custom
        break
        ;;
      3)
        configure_ssl_external
        break
        ;;
      *)
        print_color "red" "Invalid option. Please select 1, 2, or 3."
        ;;
    esac
  done
}

configure_ssl_letsencrypt() {
  echo
  print_color "bold" "🆓 Let's Encrypt SSL Setup"
  print_color "yellow" "This will install Certbot and generate free SSL certificates."
  echo
  print_color "blue" "Requirements:"
  print_color "gray" "  • Domain name must point to this server's public IP"
  print_color "gray" "  • Ports 80 and 443 must be accessible from internet"
  print_color "gray" "  • No other web server using these ports"
  echo
  
  # Domain input with validation
  while true; do
    read -e -p "Enter your domain name (e.g., payram.example.com): " DOMAIN_NAME
    
    if [[ -z "$DOMAIN_NAME" ]]; then
      print_color "red" "Domain name cannot be empty"
      continue
    fi
    
    # Basic domain validation
    if [[ ! "$DOMAIN_NAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?)*$ ]]; then
      print_color "red" "Invalid domain format. Please use format: payram.example.com"
      continue
    fi
    
    break
  done
  
  # Email for Let's Encrypt notifications
  while true; do
    read -e -p "Enter email for SSL notifications (certificate expiry alerts): " LE_EMAIL
    
    if [[ -z "$LE_EMAIL" ]]; then
      print_color "red" "Email cannot be empty"
      continue
    fi
    
    # Basic email validation
    if [[ ! "$LE_EMAIL" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]]; then
      print_color "red" "Invalid email format"
      continue
    fi
    
    break
  done
  
  echo
  print_color "yellow" "⚠️  Before proceeding:"
  print_color "gray" "  • Ensure $DOMAIN_NAME points to this server"
  print_color "gray" "  • Stop any web servers on ports 80/443"
  print_color "gray" "  • This process takes 1-3 minutes"
  echo
  
  read -e -p "Ready to generate SSL certificate? (y/N): " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    print_color "yellow" "SSL setup cancelled. Continuing without SSL..."
    SSL_CERT_PATH=""
    return 0
  fi
  
  # Install Certbot
  print_color "blue" "📦 Installing Certbot (Let's Encrypt client)..."
  if ! install_certbot; then
    print_color "red" "Failed to install Certbot. Continuing without SSL..."
    SSL_CERT_PATH=""
    return 1
  fi
  
  # Generate certificate
  print_color "blue" "🔐 Generating SSL certificate for $DOMAIN_NAME..."
  if generate_letsencrypt_cert "$DOMAIN_NAME" "$LE_EMAIL"; then
    SSL_CERT_PATH="/etc/letsencrypt/live/$DOMAIN_NAME"
    SSL_MODE="letsencrypt"
    
    print_color "green" "✅ SSL certificate generated successfully!"
    print_color "gray" "  Certificate: $SSL_CERT_PATH/fullchain.pem"
    print_color "gray" "  Private Key: $SSL_CERT_PATH/privkey.pem"
    print_color "gray" "  Expires: 90 days (auto-renewal recommended)"
    echo
    
    # Setup auto-renewal (warns when it cannot; HTTPS works all the same)
    setup_certbot_renewal "$DOMAIN_NAME" || true
    
  else
    print_color "red" "❌ Failed to generate SSL certificate"
    print_color "yellow" "Common issues:"
    print_color "gray" "  • Domain doesn't point to this server"
    print_color "gray" "  • Firewall blocking ports 80/443"
    print_color "gray" "  • Another web server is running"
    echo
    
    read -e -p "Continue without SSL? (y/N): " continue_without_ssl
    if [[ "$continue_without_ssl" =~ ^[Yy]$ ]]; then
      SSL_CERT_PATH=""
    else
      print_color "yellow" "Please fix the issues and run the script again"
      exit 1
    fi
  fi
}

configure_ssl_custom() {
  echo
  print_color "bold" "📁 Custom SSL Certificate Setup"
  print_color "yellow" "Provide the domain name your certificates are for."
  print_color "gray" "  PayRam expects your cert files at: /etc/letsencrypt/live/<domain>/"
  print_color "gray" "  Required files: fullchain.pem and privkey.pem"
  echo

  while true; do
    read -e -p "Enter your domain name (e.g. pay.example.com): " custom_domain

    if [[ -z "$custom_domain" ]]; then
      print_color "red" "Domain name cannot be empty"
      continue
    fi

    local cert_dir="/etc/letsencrypt/live/$custom_domain"

    if [[ ! -d "$cert_dir" ]]; then
      print_color "red" "❌ Directory not found: $cert_dir"
      print_color "yellow" "Make sure you have created the directory and placed your cert files there."
      read -e -p "Try a different domain? (y/N): " retry
      [[ "$retry" =~ ^[Yy]$ ]] && continue || { SSL_CERT_PATH=""; print_color "yellow" "Skipping SSL..."; return 0; }
    fi

    local missing_files=()
    [[ ! -f "$cert_dir/fullchain.pem" ]] && missing_files+=("fullchain.pem")
    [[ ! -f "$cert_dir/privkey.pem" ]]   && missing_files+=("privkey.pem")

    if [[ ${#missing_files[@]} -gt 0 ]]; then
      print_color "red" "❌ Missing files in $cert_dir: ${missing_files[*]}"
      print_color "yellow" "Make sure fullchain.pem and privkey.pem are present in $cert_dir"
      read -e -p "Try a different domain? (y/N): " retry
      [[ "$retry" =~ ^[Yy]$ ]] && continue || { SSL_CERT_PATH=""; print_color "yellow" "Skipping SSL..."; return 0; }
    fi

    SSL_CERT_PATH="$cert_dir"
    if ! validate_ssl_certificate "$SSL_CERT_PATH"; then
      print_color "red" "❌ Certificate validation failed for $custom_domain (expired, mismatched key, or invalid format)"
      SSL_CERT_PATH=""
      read -e -p "Try a different domain? (y/N): " retry
      [[ "$retry" =~ ^[Yy]$ ]] && continue || { print_color "yellow" "Skipping SSL..."; return 0; }
    fi
    SSL_MODE="custom"
    DOMAIN_NAME="$custom_domain"
    print_color "green" "✅ SSL certificates validated for $custom_domain"
    print_color "gray" "  Certificate: $SSL_CERT_PATH/fullchain.pem"
    print_color "gray" "  Private Key: $SSL_CERT_PATH/privkey.pem"
    break
  done
}

configure_ssl_external() {
  echo
  print_color "bold" "🌐 External SSL Management"
  print_color "yellow" "Configure SSL outside PayRam - often the easiest option for cloud deployments!"
  echo
  print_color "green" "🚀 EASIEST OPTION - Cloudflare (5-minute setup):"
  print_color "gray" "  1. Sign up at cloudflare.com (free tier available)"
  print_color "gray" "  2. Add your domain and change nameservers"
  print_color "gray" "  3. Enable 'Flexible' or 'Full' SSL mode"
  print_color "gray" "  4. Create A record: yourdomain.com → your-server-ip"
  print_color "gray" "  5. Done! Cloudflare handles SSL automatically"
  echo
  
  print_color "blue" "☁️  Other Cloud SSL Services:"
  print_color "gray" "  • AWS Application Load Balancer + Certificate Manager"
  print_color "gray" "  • Google Cloud Load Balancer + SSL certificates"
  print_color "gray" "  • Azure Application Gateway + Key Vault"
  echo
  
  print_color "yellow" "🔄 Self-Hosted Reverse Proxy Solutions:"
  print_color "gray" "  • Nginx with SSL termination"
  print_color "gray" "  • Apache HTTP Server with mod_ssl"
  print_color "gray" "  • Traefik with automatic Let's Encrypt"
  print_color "gray" "  • HAProxy with SSL offloading"
  echo
  
  print_color "yellow" "🛡️  Premium Security Services:"
  print_color "gray" "  • Sucuri Website Firewall"
  print_color "gray" "  • Incapsula DDoS Protection"
  print_color "gray" "  • AWS WAF with CloudFront"
  echo
  
  print_color "blue" "Setup Configuration:"
  print_color "gray" "  • PayRam will run HTTP-only (no SSL certificates needed)"
  print_color "gray" "  • Your external service handles HTTPS and forwards to PayRam"
  print_color "gray" "  • PayRam API + Dashboard at: http://localhost (port 80)"
  echo
  
  print_color "yellow" "⚠️  Important Notes:"
  print_color "red" "  • Ensure your proxy forwards real client IPs"
  print_color "red" "  • Configure proper headers: X-Forwarded-For, X-Real-IP"
  print_color "red" "  • Set X-Forwarded-Proto: https for HTTPS detection"
  print_color "red" "  • Restrict direct access to PayRam ports (firewall rules)"
  echo
  
  read -e -p "Do you want to continue with external SSL management? (y/N): " confirm_external
  if [[ "$confirm_external" =~ ^[Yy]$ ]]; then
    SSL_CERT_PATH=""
    SSL_MODE="external"
    print_color "green" "✅ External SSL management selected"
    print_color "blue" "Next steps after PayRam installation:"
    print_color "gray" "  1. Configure your reverse proxy to forward to:"
    print_color "gray" "     - http://this-server:80 (handles both API and dashboard)"
    print_color "gray" "  2. Test HTTPS connectivity through your proxy"
    print_color "gray" "  3. Configure firewall to block direct access"
    echo
  else
    print_color "yellow" "Returning to SSL configuration menu..."
    configure_ssl
  fi
}

# Supporting functions for SSL configuration

# Install Certbot based on OS
install_certbot() {
  log "INFO" "Installing Certbot for Let's Encrypt..."
  
  case "$OS_FAMILY" in
    debian)
      pkg_install snapd
      snap install --classic certbot
      ln -sf /snap/bin/certbot /usr/bin/certbot 2>/dev/null || true
      ;;
    rhel|fedora)
      pkg_install certbot
      ;;
    arch)
      pkg_install certbot
      ;;
    alpine)
      pkg_install certbot
      ;;
    macos)
      su - "$ORIGINAL_USER" -c "brew install certbot"
      ;;
    *)
      print_color "red" "Certbot installation not supported on $OS_FAMILY"
      return 1
      ;;
  esac
  
  # Verify installation
  if command -v certbot &>/dev/null; then
    log "SUCCESS" "Certbot installed successfully"
    certbot --version
    return 0
  else
    log "ERROR" "Certbot installation failed"
    return 1
  fi
}

# Generate Let's Encrypt certificate
generate_letsencrypt_cert() {
  local domain="$1"
  local email="$2"
  
  log "INFO" "Generating Let's Encrypt certificate for $domain..."
  
  # Stop any services that might be using port 80
  if command -v systemctl &>/dev/null; then
    systemctl stop apache2 2>/dev/null || true
    systemctl stop nginx 2>/dev/null || true
    systemctl stop httpd 2>/dev/null || true
  fi
  
  # Generate certificate using standalone mode
  if certbot certonly \
    --standalone \
    --non-interactive \
    --agree-tos \
    --email "$email" \
    --domains "$domain" \
    --expand \
    --keep-until-expiring; then
    
    log "SUCCESS" "Certificate generated for $domain"
    return 0
  else
    log "ERROR" "Failed to generate certificate for $domain"
    return 1
  fi
}

# --- AUTOMATIC RENEWAL OF THE CERTIFICATE ---
CERTIFICATE_SCRIPT="/usr/local/sbin/payram-certificate"
CERTIFICATE_JOB="/etc/cron.d/payram-certbot-renewal"
CERTIFICATE_JOB_ALPINE="/etc/periodic/daily/payram-certificate"
CERTIFICATE_STOPPED="/var/lib/payram-certificate.stopped"   # PayRam is off for a renewal

# Fails when nothing will run the job; the script itself can be used by hand then.
setup_certbot_renewal() {
  local domain="$1"
  install_certificate_script || return 1
  if [[ -d /etc/periodic/daily ]]; then
    # Alpine's cron does not read /etc/cron.d.
    rm -f "$CERTIFICATE_JOB"
    printf '#!/bin/sh\nexec %s renew %s\n' "$CERTIFICATE_SCRIPT" "$domain" > "$CERTIFICATE_JOB_ALPINE" || return 1
    chmod 755 "$CERTIFICATE_JOB_ALPINE"
  else
    mkdir -p "$(dirname "$CERTIFICATE_JOB")"
    cat > "$CERTIFICATE_JOB" << EOF || return 1
# PayRam's HTTPS certificate: once a day, renewed only when it is due. At boot,
# PayRam is started if the power was lost during a renewal.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin
@reboot root $CERTIFICATE_SCRIPT start
$(( RANDOM % 60 )) $(( RANDOM % 24 )) * * * root $CERTIFICATE_SCRIPT renew $domain
EOF
    chmod 644 "$CERTIFICATE_JOB"
  fi
  if ! ensure_cron; then
    log "WARN" "cron does not run on this server, so the certificate for $domain is NOT renewed by itself. Start cron, or run this every month: sudo $CERTIFICATE_SCRIPT renew $domain"
    return 1
  fi
}

# Cloud images of some systems come without cron: the job would never run.
ensure_cron() {
  local package=cronie service=crond
  if cron_runs; then return 0; fi
  detect_system_info
  case "$PACKAGE_MANAGER" in
    apt) package=cron; service=cron ;;
    pacman) service=cronie ;;
  esac
  if ! command -v cron >/dev/null 2>&1 && ! command -v crond >/dev/null 2>&1; then
    pkg_install "$package" || return 1
  fi
  service_enable "$service" || true
  service_start "$service" || true
  sleep 2
  cron_runs
}

cron_runs() {
  if command -v pgrep >/dev/null 2>&1; then pgrep -x 'crond?' >/dev/null 2>&1; return; fi
  command -v cron >/dev/null 2>&1 || command -v crond >/dev/null 2>&1
}

# A renewal has PayRam stopped just now and starts it again in a moment.
wait_for_certificate_renewal() {
  local tries=36
  [[ -e "$CERTIFICATE_STOPPED" ]] || return 0
  log "INFO" "Waiting for the renewal of the certificate to finish..."
  while [[ -e "$CERTIFICATE_STOPPED" ]] && (( tries > 0 )); do sleep 5; tries=$((tries - 1)); done
  # Stopped or restarted while it still starts, PayRam does not end its database cleanly.
  wait_until_payram_answers 2 || true
}

# A renewal that began while PayRam was stopped holds port 80 for a few seconds.
wait_for_port_80() {
  local tries=24
  [[ " ${RETAINED_PORTS:-} " == *" 80:80 "* ]] || return 0
  while (( tries > 0 )) && ! is_port_free 80; do sleep 5; tries=$((tries - 1)); done
  return 0
}

# payram-updater holds this lock while it changes PayRam (so does a renewal), and
# refuses an update while someone else holds it. Without it, an update that starts
# by itself and this script would delete each other's way back. Kept (file 9)
# until it is released or this script ends.
hold_updater_lock() {
  local dir tries=36
  dir="$(sed -n 's/^STATE_DIR=//p' "$UPDATER_ENV_FILE" 2>/dev/null | tail -n 1 | tr -d "\"'")"
  dir="${dir:-/var/lib/payram-updater}"
  if [[ ! -d "$dir" ]] || ! command -v flock >/dev/null 2>&1; then return 0; fi
  exec 9>>"$dir/container.lock"
  until flock -n 9; do
    if (( tries == 36 )); then log "INFO" "PayRam is being updated, or its certificate renewed, right now. Waiting until that is done..."; fi
    tries=$((tries - 1))
    if (( tries == 0 )); then
      exec 9>&-
      log "ERROR" "PayRam is still being updated. Nothing was changed; run this again when that is done (see: payram-updater status)."
      return 1
    fi
    sleep 5
  done
}
release_updater_lock() { exec 9>&-; }

# Every stop for an update or a new configuration goes through here. A renewal
# that has PayRam stopped just now would start it again in the middle of it,
# onto files that are being copied.
stop_payram() {
  wait_for_certificate_renewal
  docker stop -t "$1" payram >/dev/null || return 1
  rm -f "$CERTIFICATE_STOPPED"
}

# The commands certbot runs around a renewal, and the daily job. Let's Encrypt
# checks the domain on port 80, which PayRam holds: without them every renewal
# fails and HTTPS ends after 90 days. PayRam is started again only when this
# stopped it, so a renewal never starts it in the middle of an update.
install_certificate_script() {
  mkdir -p "$(dirname "$CERTIFICATE_SCRIPT")"
  certificate_script > "$CERTIFICATE_SCRIPT.partial" && chmod 755 "$CERTIFICATE_SCRIPT.partial" \
    && mv -f "$CERTIFICATE_SCRIPT.partial" "$CERTIFICATE_SCRIPT"
}
certificate_script() {
  cat << 'EOF'
#!/bin/sh
# Written by setup_payram.sh. Renews PayRam's Let's Encrypt certificate:
#   payram-certificate renew DOMAIN [certbot options]
# certbot runs "stop" and "start" around it, only when a renewal is due.
stopped=/var/lib/payram-certificate.stopped
# payram-updater holds this lock while it changes PayRam. A renewal waits for it,
# then holds it itself until PayRam runs again, so an update that starts meanwhile
# is refused with nothing changed. It waits rather than gives up: certbot would go
# on without PayRam stopped, and could take port 80 from the new version.
updater_lock() {
  dir="$(sed -n 's/^STATE_DIR=//p' /etc/payram/updater.env 2>/dev/null | tail -n 1 | tr -d "\"'")"
  dir="${dir:-/var/lib/payram-updater}"
  if [ ! -d "$dir" ] || ! command -v flock >/dev/null 2>&1; then return 0; fi
  exec 9>>"$dir/container.lock" || return 0
  chmod 600 "$dir/container.lock"
  tries=180
  until flock -n 9; do
    tries=$((tries - 1))
    if [ "$tries" -eq 0 ]; then
      echo "PayRam is being updated; the certificate is renewed tomorrow" >&2
      return 1
    fi
    sleep 5
  done
}

# The updater and the installer keep these next to PayRam while they replace it
# (the second one can be left behind by a power loss: only a fresh one counts).
being_updated() {
  docker inspect --type container payram-next >/dev/null 2>&1 && return 0
  since="$(docker inspect --type container --format '{{.State.FinishedAt}}' payram-previous 2>/dev/null)" || return 1
  since="$(date -u -d "$since" +%s 2>/dev/null)" || return 0
  [ $(( $(date -u +%s) - since )) -lt 3600 ]
}
case "$1" in
  stop)
    updater_lock || exit 1
    if being_updated; then
      echo "PayRam is being updated; the certificate is renewed tomorrow" >&2
      exit 1
    fi
    if [ "$(docker inspect --type container --format '{{.State.Running}}' payram 2>/dev/null)" = true ]; then
      : > "$stopped"
      # Keeps the lock (file 9) after this ends, until "start" or ten minutes later.
      ( trap '' HUP INT TERM; n=600; while [ -e "$stopped" ] && [ "$n" -gt 0 ]; do sleep 1; n=$((n - 1)); done ) </dev/null >/dev/null 2>&1 &
      docker stop -t 60 payram >/dev/null
    fi ;;
  start)
    # Docker may still be starting itself (at boot), port 80 still closing.
    for wait in 5 5 10 10 30 0; do
      [ -e "$stopped" ] || exit 0
      if docker start payram >/dev/null; then rm -f "$stopped"; exit 0; fi
      sleep "$wait"
    done
    exit 1 ;;
  renew)
    domain="$2"; shift 2
    trap : HUP INT TERM   # a lost connection ends certbot, not this: PayRam must run again
    # The job runs at a random time already; certbot's own wait of up to eight
    # minutes only keeps every other certbot out.
    certbot renew --cert-name "$domain" --quiet --no-random-sleep-on-renew --pre-hook "$0 stop" --post-hook "$0 start" "$@"
    result=$?
    # Off since an earlier renewal was cut off (and not for one that runs now).
    pgrep -f 'bin/certbot' >/dev/null 2>&1 || "$0" start
    # Other certificates on this server, which the job always renewed too.
    for other in /etc/letsencrypt/renewal/*.conf; do
      other="$(basename "$other" .conf)"
      [ $# -gt 0 ] || [ "$other" = "$domain" ] || certbot renew --cert-name "$other" --quiet --no-random-sleep-on-renew || true
    done
    exit "$result" ;;
  *) echo "Usage: payram-certificate renew DOMAIN" >&2; exit 64 ;;
esac
EOF
}

# Ask Let's Encrypt's test service for a renewal, with PayRam running as it will
# be on the day. (Before, this ran while PayRam was stopped and always passed.)
check_certificate_renewal() {
  local domain="$1"
  release_updater_lock   # the renewal takes it itself
  log "INFO" "Testing the automatic renewal of the certificate. PayRam pauses for a moment..."
  if "$CERTIFICATE_SCRIPT" renew "$domain" --dry-run; then
    if cron_runs; then
      print_color "green" "✅ The certificate for $domain renews by itself"
    else
      print_color "yellow" "The certificate for $domain can be renewed, but not by itself (see the warning above)"
    fi
  else
    log "WARN" "The certificate for $domain could not be renewed in a test. Check that $domain points to this server and that port 80 is open, then run: sudo $CERTIFICATE_SCRIPT renew $domain --dry-run"
  fi
  return 0
}

# --update: an install from before 3.15 has a daily job that can never renew.
# Replace it, and renew at once when the certificate is about to end or has.
# Never fails the update.
repair_certificate_renewal() {
  local domain record file before scheduled=true repaired=false
  domain="$(get_current_ssl_domain)"
  record="/etc/letsencrypt/renewal/$domain.conf"
  file="/etc/letsencrypt/live/$domain/fullchain.pem"
  if [[ -z "$domain" || "${SSL_MODE:-}" == custom || "$OS_FAMILY" == macos ]]; then return 0; fi

  # certbot's own record says how the certificate was made. A merchant's own
  # certificate has none; one made another way, or with hooks of their own, is
  # theirs to renew.
  if ! grep -qsE '^authenticator *= *standalone' "$record" || ! command -v certbot >/dev/null 2>&1 \
     || grep -E '^(pre|post)_hook' "$record" | grep -qv "$CERTIFICATE_SCRIPT"; then
    if [[ "${SSL_MODE:-}" == letsencrypt ]]; then
      log "WARN" "The certificate for $domain is not one this installer can renew. Make sure that something else renews it (see: certbot certificates)"
    fi
    return 0
  fi
  # Installs from before March 2026 did not save this.
  if [[ -z "${SSL_MODE:-}" ]]; then
    SSL_MODE=letsencrypt
    save_configuration || true
  fi

  if [[ "$(cat "$CERTIFICATE_SCRIPT" 2>/dev/null)" != "$(certificate_script)" ]] \
     || ! grep -qs "renew $domain\$" "$CERTIFICATE_JOB" "$CERTIFICATE_JOB_ALPINE"; then
    repaired=true
  fi
  setup_certbot_renewal "$domain" || scheduled=false

  release_updater_lock   # the renewal takes it itself
  # Never pause a PayRam that is still starting: it may be migrating its database.
  if ! wait_until_payram_answers "$HEALTH_WAIT_MINUTES"; then
    log "WARN" "PayRam does not answer yet, so the renewal of the certificate for $domain was not tested"
    return 0
  fi
  if openssl x509 -in "$file" -noout -checkend $((30*24*3600)) >/dev/null 2>&1; then
    if [[ "$repaired" == true && "$scheduled" == true ]]; then check_certificate_renewal "$domain"; fi
    return 0
  fi
  if pgrep -f 'bin/certbot' >/dev/null 2>&1; then
    log "INFO" "The certificate for $domain is being renewed by its daily job right now"
    return 0
  fi
  log "INFO" "The certificate for $domain has ended or ends within 30 days. Renewing it now; PayRam pauses for a moment..."
  before="$(openssl x509 -in "$file" -noout -enddate 2>/dev/null || true)"
  if ! "$CERTIFICATE_SCRIPT" renew "$domain"; then
    log "WARN" "The certificate for $domain could not be renewed (${before/notAfter=/it ends }). Check that $domain points to this server and that port 80 is open, then run: sudo $CERTIFICATE_SCRIPT renew $domain"
  elif [[ "$(openssl x509 -in "$file" -noout -enddate 2>/dev/null || true)" != "$before" ]]; then
    log "SUCCESS" "The certificate for $domain is renewed$([[ "$scheduled" == false ]] || echo ", and renews by itself from now on")"
  fi
  return 0
}

# Validate SSL certificate
validate_ssl_certificate() {
  local cert_path="$1"
  local cert_file="$cert_path/fullchain.pem"
  local key_file="$cert_path/privkey.pem"
  
  log "INFO" "Validating SSL certificate..."
  
  # Check if openssl is available
  if ! command -v openssl &>/dev/null; then
    log "WARN" "OpenSSL not available for certificate validation"
    return 1
  fi

  # Validate certificate format
  if ! openssl x509 -in "$cert_file" -noout -text &>/dev/null; then
    log "ERROR" "Invalid certificate format"
    return 1
  fi

  # Validate private key format (supports RSA and EC)
  if ! openssl pkey -in "$key_file" -noout -text &>/dev/null 2>&1; then
    log "ERROR" "Invalid private key format"
    return 1
  fi

  # Check if certificate and private key match (by public key digest)
  local cert_pubkey_digest
  local key_pubkey_digest
  cert_pubkey_digest="$(openssl x509 -in "$cert_file" -noout -pubkey 2>/dev/null \
                        | openssl pkey -pubin -outform pem 2>/dev/null \
                        | openssl dgst -sha256 2>/dev/null)"
  key_pubkey_digest="$(openssl pkey -in "$key_file" -pubout -outform pem 2>/dev/null \
                      | openssl dgst -sha256 2>/dev/null)"
  if [[ -z "$cert_pubkey_digest" || -z "$key_pubkey_digest" || \
        "$cert_pubkey_digest" != "$key_pubkey_digest" ]]; then
    log "ERROR" "Certificate and private key do not match"
    return 1
  fi

  # Check certificate expiration using openssl (portable)
  if ! openssl x509 -in "$cert_file" -noout -checkend 0 >/dev/null 2>&1; then
    log "ERROR" "Certificate has expired"
    return 1
  fi
  # Warn if expiring within 30 days
  if ! openssl x509 -in "$cert_file" -noout -checkend $((30*24*3600)) >/dev/null 2>&1; then
    print_color "yellow" "⚠️  Certificate expires within 30 days"
  else
    print_color "green" "✅ Certificate validity is more than 30 days"
  fi

  log "SUCCESS" "SSL certificate validation passed"
  return 0
}

# Remove Let's Encrypt certificate and renewal cron for a given domain
cleanup_letsencrypt_cert() {
  local domain="$1"
  log "INFO" "Removing the Let's Encrypt certificate for: $domain"

  if command -v certbot >/dev/null 2>&1; then
    if certbot delete --cert-name "$domain" --non-interactive --quiet 2>/dev/null; then
      print_color "green" "   ✅ Certificate deleted for $domain"
    else
      print_color "yellow" "   ⚠️  Could not delete certificate for $domain (may not exist)"
    fi
  else
    print_color "yellow" "   ⚠️  certbot not found — certificate files not deleted"
  fi
}

# The script stays: certbot's record of a kept certificate names it.
remove_certificate_job() {
  rm -f "$CERTIFICATE_JOB" "$CERTIFICATE_JOB_ALPINE"
  # A certificate that is kept is renewed by certbot itself: not with PayRam stopped.
  sed -i -E "\#^(pre|post)_hook = $CERTIFICATE_SCRIPT #d" /etc/letsencrypt/renewal/*.conf 2>/dev/null || true
  print_color "green" "   ✅ PayRam's daily renewal job removed"
}

test_postgres_connection() {
  log "INFO" "Testing database connection..."
  
  # Create temporary .pgpass file for secure authentication
  local pgpass_file=$(mktemp)
  # In this file : and \ are written as \: and \\.
  printf '%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_USER" "$DB_PASSWORD" | sed 's/[\\:]/\\&/g' | paste -sd : - > "$pgpass_file"
  chmod 600 "$pgpass_file"
  
  # Test connection, with the TLS settings PayRam will use. psql's first error
  # line is kept in DB_TEST_ERROR (it names no password).
  local tls_env=() line err_file rc=0
  while IFS= read -r line; do [[ -n "$line" ]] && tls_env+=("$line"); done < <(host_database_tls_env)
  err_file="$(mktemp)"
  env LC_ALL=C PGPASSFILE="$pgpass_file" ${tls_env[@]+"${tls_env[@]}"} psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -c "\q" >/dev/null 2>"$err_file" || rc=$?
  DB_TEST_ERROR="$(grep -m1 -v '^[[:space:]]*$' "$err_file" 2>/dev/null || true)"
  rm -f "$pgpass_file" "$err_file"
  return "$rc"
}

# True when the last connection test failed only because the server offers no
# TLS (libpq: "server does not support SSL, but SSL was required").
server_lacks_tls() {
  [[ "${DB_TEST_ERROR:-}" == *"does not support SSL"* ]]
}

# --- DATABASE BACKUP HINT ---
# The one place that knows how to dump the database. The bundled PostgreSQL uses
# peer authentication for the postgres user over the container's local socket
# and a password login for everything else, so the dump runs as postgres. An
# external database has no bundled server to exec into.
BUNDLED_DB_DUMP_COMMAND="docker exec -u postgres payram pg_dump -d payram"

# True when the database is the PostgreSQL inside the PayRam container.
database_is_bundled() {
  is_loopback_host "${DB_HOST:-localhost}"
}
is_loopback_host() { [[ "$1" == localhost || "$1" == 127.0.0.1 ]]; }

# print_database_backup_hint [OUTPUT_FILE] [stopped]: one hint line. "stopped" is
# the form for a container that is not running.
print_database_backup_hint() {
  local out="${1:-backup.sql}"
  if ! database_is_bundled; then
    print_color "gray" "  # This is an external database (${DB_HOST:-}): use your database host's own backup"
  elif [[ "${2:-}" == "stopped" ]]; then
    print_color "gray" "  docker start payram && $BUNDLED_DB_DUMP_COMMAND > $out && docker stop payram"
  else
    print_color "gray" "  $BUNDLED_DB_DUMP_COMMAND > $out"
  fi
}

# --- INSTALL KEY (v3.14) ---
# The install key (called AES_KEY before v3.14) decrypts the hot wallet keys
# and every other sealed value in the database. From v3.14 it lives in
#   <data dir>/keys/install.key          ($PAYRAM_CORE_DIR/keys/install.key)
# The data dir is bind-mounted at /root/payram, so the container reads
# /root/payram/keys/install.key and keeps the key itself: no `-e AES_KEY` is
# passed for a new install, and the key is no longer in `docker inspect` or
# in a file named after it. The keys folder is part of the data directory
# and MUST be backed up together with the database.
#
# The container adopts a key file that is already there and writes the empty
# marker keys/.install-key-in-file. An install made before v3.14 (key in
# config.env or in ~/.payraminfo/aes/<key>) gets its key file from this script
# on the first update, so a v3.14 image is never handed the key.
INSTALL_KEY_FILE_NAME="install.key"
# --yes: answer the optional questions with their default (yes), and take the
# target version in an update without asking.
ASSUME_YES=false
# --unattended: install without questions (implies --yes).
UNATTENDED=false
# yes when a new install's releases may install by themselves (ask_auto_update)
AUTO_UPDATE=no
INSTALL_KEY_MARKER_NAME=".install-key-in-file"

# True once the container has stored the install key itself.
install_key_persisted_by_core() {
  [[ -f "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_MARKER_NAME" ]]
}

# Echo the first line of FILE with all whitespace removed. Nothing when the
# file is missing or unreadable.
read_key_file() {
  local line=""
  if [[ -f "$1" && -r "$1" ]]; then
    IFS= read -r line < "$1" || true
  fi
  printf '%s' "${line//[[:space:]]/}"
}

# Echo the key in a pre-v3.14 key file (~/.payraminfo/aes/<key>, one line
# "AES_KEY=<key>"); nothing when it has none.
read_old_key_value() {
  local line="" value=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      AES_KEY=*) value="${line#AES_KEY=}"; break ;;
    esac
    line=""
  done < "$1"
  printf '%s' "${value//[[:space:]\"\']/}"
}

# Set AES_KEY from the key sources, in order: keys/install.key (the container
# reads this file, so it wins), then AES_KEY saved in config.env (already
# loaded), then the single pre-v3.14 file ~/.payraminfo/aes/<key>. Prints
# nothing and never prints the key.
resolve_install_key() {
  local saved="${AES_KEY:-}" from_file="" f count=0 only=""
  from_file="$(read_key_file "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME")"

  if [[ -z "$saved" && -d "$PAYRAM_INFO_DIR/aes" ]]; then
    for f in "$PAYRAM_INFO_DIR"/aes/*; do
      [[ -f "$f" ]] || continue
      count=$((count + 1))
      only="$f"
    done
    # Several files and no way to tell which one PayRam uses: guess nothing.
    if [[ "$count" -eq 1 ]]; then
      saved="$(read_old_key_value "$only")"
    fi
  fi

  if [[ -n "$from_file" ]]; then
    if [[ -n "$saved" && "$saved" != "$from_file" ]]; then
      log "WARN" "The saved install key differs from $PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME; using the key file, which is the one PayRam reads"
    fi
    AES_KEY="$from_file"
  else
    AES_KEY="$saved"
  fi
  return 0
}

# Write AES_KEY to keys/install.key (mode 0400, keys folder 0750) when the file
# does not exist yet. An existing file is never replaced: it is the key
# PayRam reads. The key goes through printf and a temporary file in the same
# folder, never through a command line. Old ~/.payraminfo/aes/<key> files are
# left where they are; no new ones are created.
persist_install_key() {
  local dir="$PAYRAM_CORE_DIR/keys" file tmp
  file="$dir/$INSTALL_KEY_FILE_NAME"
  if [[ -z "${AES_KEY:-}" ]]; then
    log "ERROR" "No install key to save"
    return 1
  fi
  [[ -s "$file" ]] && return 0
  # One line of visible characters, so the file reads back as the same value.
  # (A key migrated from an older install may have any such format.)
  if [[ ! "$AES_KEY" =~ ^[[:graph:]]+$ ]]; then
    log "ERROR" "The install key is not a single line of visible characters; not writing $file"
    return 1
  fi
  if ! (
    umask 077
    mkdir -p "$dir" || exit 1
    chmod 0750 "$dir" || exit 1
    tmp="$(mktemp "$dir/.install.key.XXXXXX")" || exit 1
    if ! printf '%s' "$AES_KEY" > "$tmp" || ! chmod 0400 "$tmp" || ! mv -f "$tmp" "$file"; then
      rm -f "$tmp"
      exit 1
    fi
  ); then
    log "ERROR" "Could not write the install key to $file"
    return 1
  fi
  log "INFO" "Install key saved to $file (mode 0400)"
  return 0
}

# Echo the x.y.z version of the payramapp/payram image REF (a "name:tag"
# reference), or nothing when it cannot be told. ONE rule: the image's
# org.opencontainers.image.version label first (set on every release image,
# 3.10.0 to 3.13.0 checked; arm64 images carry "-arm64" after the version),
# then a numeric tag (3.14.0, v3.14.0, 3.14.0-arm64). A tag like "latest" is
# only as good as the label. The image has to be local for the label to be read.
payram_image_version() {
  local ref="$1" label="" tag
  label="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$ref" 2>/dev/null || true)"
  label="${label#v}"
  if [[ "$label" =~ ^([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi
  tag="${ref##*:}"
  tag="${tag#v}"
  if [[ "$tag" =~ ^([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
  return 0
}

# True when image REF is older than 3.14.0 (it reads the install key only from
# its environment). When the version cannot be told the image is treated as old
# and handed the key, so it still starts, and the merchant is told.
image_predates_key_file() {
  local ref="$1" version
  version="$(payram_image_version "$ref")"
  if [[ -z "$version" ]]; then
    log "WARN" "Cannot tell which PayRam version $ref is (no version label, no numeric tag); treating it as older than 3.14, so the install key is passed through the container environment"
    return 0
  fi
  version_predates_security_release "$version"
}

# The first core version with the security release: install key in
# keys/install.key, new database login, prepare-rollback, API on loopback.
# 3.13.x is the Smart Bridge hotfix line cut from 3.12.0 and has none of it.
# Every version gate in this script compares against this one value, and
# payram-updater uses the same one.
SECURITY_RELEASE_VERSION="3.14.0"
# The first version whose `payram check-database` tests its own connection.
DATABASE_CHECK_VERSION="3.15.0"

# True when the x.y.z version is older than SECURITY_RELEASE_VERSION.
version_predates_security_release() {
  version_is_below "$1" "$SECURITY_RELEASE_VERSION"
}

# version_is_below VERSION OTHER: both x.y.z.
version_is_below() {
  local -a have want
  local i
  IFS=. read -r -a have <<< "$1"
  IFS=. read -r -a want <<< "$2"
  for i in 0 1 2; do
    (( 10#${have[i]:-0} < 10#${want[i]:-0} )) && return 0
    (( 10#${have[i]:-0} > 10#${want[i]:-0} )) && return 1
  done
  return 1
}

# True when image REF is known to be v3.14 or newer (silent when it cannot be told).
image_has_security_release() {
  local version
  version="$(payram_image_version "$1")"
  [[ -n "$version" ]] && ! version_predates_security_release "$version"
}

# Said before the merchant confirms an update from a version older than v3.14 to
# v3.14 or newer: core ends the payouts that were not sent yet (seal-payouts).
# A target whose version cannot be told (latest) counts as newer.
warn_waiting_payouts_end_at_update() {
  local running="$1" target
  target="$(payram_image_version "payramapp/payram:$IMAGE_TAG")"
  [[ -n "$running" ]] && version_predates_security_release "$running" || return 0
  [[ -n "$target" ]] && version_predates_security_release "$target" && return 0
  log "WARN" "Payouts still waiting are not carried over to PayRam $SECURITY_RELEASE_VERSION: they are marked failed without being sent, and you create them again after the update. Payouts already sent are not affected."
}

# True when the container must be handed AES_KEY through its environment:
# only an image older than v3.14, which reads nothing else. A v3.14 image
# reads keys/install.key (persisted before the container starts), so it is
# never handed the key: the key would stay in `docker inspect`.
install_key_env_needed() {
  [[ -n "${AES_KEY:-}" ]] || return 1
  image_predates_key_file "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
}

# --- GOING BACK BELOW v3.14 ---
# v3.14 re-seals stored values and changes the database login, so an older image
# cannot start on its data until core's `prepare-rollback` has undone that.
# prepare-rollback prints one JSON line {ok, changed, error} and exits 0 (done),
# 2 (refused, nothing changed) or 3 (partly done). Once it has changed anything,
# the container carries a lock that makes it refuse every start until
# `cancel-rollback` runs inside it, so a prepared container is never `docker
# start`ed: it is cancelled while it still runs, or it is replaced by a new one.

# True when the container named payram is running.
payram_container_running() {
  docker ps --filter name=payram --filter status=running --format '{{.Names}}' 2>/dev/null | grep -wq '^payram$'
}

# Echo the x.y.z version of the image the existing payram container runs
# (silent when it cannot be told). Read it BEFORE a download can move the tag.
running_payram_version() {
  local ref
  ref="$(detect_container_image)"
  [[ -n "$ref" ]] || return 0
  payram_image_version "$ref"
}

# The "error" text of a prepare-rollback / cancel-rollback JSON line.
rollback_report_error() {
  printf '%s' "$1" | sed -En 's/.*"error"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p'
}

# Put PayRam back on the image it ran (REF) after a prepare-rollback that may have
# changed it. While the container still runs, the rollback lock is cancelled and the
# container restarted, so every program starts again, and the script waits for it
# to answer. A prepared container that is stopped refuses to start (it exits at
# once, and cancel-rollback cannot run in it), so it is replaced by a new one from
# the same image and spec (ports, settings), which carries no lock. Always says
# what happened.
restore_payram_after_failed_prepare() {
  local ref="$1" running_tag target_tag
  if docker exec payram /payram cancel-rollback >/dev/null 2>&1; then
    log "INFO" "Rollback lock removed; restarting PayRam so every program starts again..."
    if docker restart payram >/dev/null 2>&1 && payram_container_running; then
      if perform_health_check; then
        log "SUCCESS" "PayRam is running again on the newer version. Nothing was changed; the update to ${IMAGE_TAG:-$DEFAULT_IMAGE_TAG} was not done."
      else
        log "WARN" "PayRam was restarted but does not answer yet. Check: docker logs payram"
      fi
      return 0
    fi
    log "WARN" "The restart did not work; the container is replaced instead"
  elif payram_container_running; then
    log "ERROR" "Could not remove the rollback lock. Run this yourself, then restart: docker exec payram /payram cancel-rollback && docker restart payram"
    return 1
  else
    log "WARN" "The container is stopped and prepared for a rollback, so it would exit again at start; it is replaced instead"
  fi
  running_tag="$(payram_image_tag "$ref")"
  if [[ -z "$running_tag" ]]; then
    log "ERROR" "Cannot tell which version to put back (the container ran ${ref:-an unknown image}). Start PayRam from that image yourself; do not 'docker start payram'."
    return 1
  fi
  # run_payram_container reads IMAGE_TAG: use the image that ran, then restore the target.
  target_tag="${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  docker stop payram >/dev/null 2>&1 || true
  if ! docker rm -v payram >/dev/null 2>&1; then
    log "ERROR" "Could not remove the prepared container. Run: docker rm -f payram  - then this script again with --tag=$running_tag to put the newer version back."
    return 1
  fi
  IMAGE_TAG="$running_tag"
  run_payram_container || true
  IMAGE_TAG="$target_tag"
  if payram_container_running; then
    log "SUCCESS" "PayRam was replaced by a new container on payramapp/payram:$running_tag (the newer version, no rollback lock). The update to $target_tag was not done."
    return 0
  fi
  log "ERROR" "The replacement container did not start. Check: docker logs payram. To try again: this script with --update --tag=$running_tag"
  return 1
}

# Run `/payram prepare-rollback` in the running container. Returns 0 only when it
# exits 0. Otherwise says why (core's own text), cancels the rollback lock while
# the container still runs when anything may have changed, and returns 1.
prepare_rollback_in_container() {
  local out rc=0 report text changed=false
  log "INFO" "PayRam $1 is running and ${IMAGE_TAG:-$DEFAULT_IMAGE_TAG} is older: preparing the data for the older version first (docker exec payram /payram prepare-rollback). This can take several minutes; do not interrupt it."
  out="$(docker exec payram /payram prepare-rollback 2>/dev/null)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    log "SUCCESS" "PayRam is prepared for the older version"
    return 0
  fi
  report="$(printf '%s\n' "$out" | tail -n 1)"
  text="$(rollback_report_error "$report")"
  [[ "$report" =~ \"changed\"[[:space:]]*:[[:space:]]*true ]] && changed=true
  # 1, 2, 126, 127: refused or could not run, so nothing changed (unless core says so).
  case "$rc" in 1|2|126|127) ;; *) changed=true ;; esac
  log "ERROR" "PayRam could not be prepared for the older version (exit $rc): ${text:-no reason given}"
  if [[ "$changed" == true ]]; then
    log "WARN" "prepare-rollback may have changed PayRam (some programs may be stopped, a rollback lock may be set)"
    restore_payram_after_failed_prepare "${2:-}" || true
  else
    log "INFO" "Nothing was changed: the existing PayRam container is untouched and still running"
  fi
  return 1
}

# Overwrite FILE and remove it (shred where it exists, else one pass of random
# bytes). Best effort: on a journaling or copy-on-write filesystem old blocks
# can survive, which is why the key file is the only place the key is kept.
shred_file() {
  local file="$1" size
  if command -v shred >/dev/null 2>&1 && shred -u "$file" 2>/dev/null; then
    return 0
  fi
  size="$(wc -c < "$file" | tr -d '[:space:]')"
  if [[ -n "$size" && "$size" -gt 0 ]]; then
    dd if=/dev/urandom of="$file" bs=1 count="$size" conv=notrunc 2>/dev/null || true
  fi
  rm -f "$file"
}

# Offer to remove the pre-v3.14 key files ~/.payraminfo/aes/<key>, which hold
# the key in a second place and are named after it. Only when it is safe:
# keys/install.key is not empty, the container has stored the key itself (the
# marker exists), and the old file holds the same value. A file with another
# value is never touched. Enter means yes, ASSUME_YES (--yes) skips the
# question, no answer at all (no terminal) keeps the file. The file names are
# keys and are never printed.
offer_old_key_file_removal() {
  local dir="$PAYRAM_INFO_DIR/aes" current f answer
  local matching=() others=0
  [[ -d "$dir" ]] || return 0
  current="$(read_key_file "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME")"
  [[ -n "$current" ]] || return 0
  for f in "$dir"/*; do
    [[ -f "$f" ]] || continue
    if [[ "$(read_old_key_value "$f")" == "$current" ]]; then
      matching+=("$f")
    else
      others=$((others + 1))
    fi
  done
  if [[ "$others" -gt 0 ]]; then
    log "WARN" "$others other file(s) in $dir hold a different key and are left alone"
  fi
  [[ ${#matching[@]} -gt 0 ]] || return 0
  if ! install_key_persisted_by_core; then
    log "INFO" "The old key file in $dir will be offered for removal after PayRam has stored the key itself (next update)"
    return 0
  fi

  if [[ "$ASSUME_YES" == true ]]; then
    answer="y"
  else
    echo
    print_color "yellow" "🔑 $dir still holds the install key in a file named after it."
    print_color "gray" "   PayRam now reads it from $PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME, so the old copy can be removed."
    if ! read -e -p "   Remove it securely? [Y/n]: " answer; then
      log "INFO" "No answer; the old key file is kept"
      return 0
    fi
  fi
  if [[ -n "$answer" && ! "$answer" =~ ^[Yy]$ ]]; then
    log "INFO" "The old key file is kept"
    return 0
  fi
  for f in "${matching[@]}"; do
    shred_file "$f"
  done
  rmdir "$dir" 2>/dev/null || true
  log "SUCCESS" "Removed the old key file; the key is only in $PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME"
}

# Install key generation for hot wallet encryption
generate_aes_key() {
  AES_KEY="$(read_key_file "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME")"
  if [[ -n "$AES_KEY" ]]; then
    log "INFO" "Using the install key that is already in $PAYRAM_CORE_DIR/keys"
    return 0
  fi

  echo
  print_color "bold" "🔐 Hot Wallet Encryption Setup"
  print_color "yellow" "PayRam follows a 'minimal key storage' security philosophy:"
  print_color "gray" "  • 🔒 Cold wallets: Keys NEVER stored on server (maximum security)"
  print_color "gray" "  • 💰 Deposit wallets: Keys NOT stored, uses smart sweep technology"
  print_color "gray" "  • 🔥 Hot wallet: ONLY wallet with keys on server (for withdrawals)"
  echo
  
  print_color "blue" "Hot Wallet Purpose & Security:"
  print_color "gray" "  • Enables automatic withdrawals and operations"
  print_color "gray" "  • Private keys encrypted with AES-256 (military-grade)"
  print_color "gray" "  • Keys stored locally, never transmitted"
  echo
  
  print_color "yellow" "⚠️  Hot Wallet Security Guidelines:"
  print_color "red" "  • Store MINIMAL funds only (recommended: <\$1,000 equivalent)"
  print_color "red" "  • Hot wallet = convenient but higher risk"
  print_color "red" "  • Most funds should stay in cold storage"
  print_color "red" "  • Regular withdrawal of excess funds to cold wallet"
  echo
  
  if [[ "$UNATTENDED" != true ]]; then
    read -e -p "Press [Enter] to generate AES-256 encryption key for hot wallet..."
  fi
  
  print_color "cyan" "🔮 Generating your encryption key..."
  print_color "yellow" "⚡ Using OpenSSL's cryptographic random number generator..."
  print_color "blue" "🔐 Forging your AES-256 encryption key..."
  
  log "INFO" "Generating secure AES-256 encryption key for hot wallet protection..."
  AES_KEY="$(openssl rand -hex 32 2>/dev/null)" || AES_KEY=""
  # Exactly what `openssl rand -hex 32` gives: 64 lowercase hex characters. A
  # broken or missing openssl must stop the install, not write a weak key.
  if [[ ! "$AES_KEY" =~ ^[0-9a-f]{64}$ ]]; then
    AES_KEY=""
    log "ERROR" "Could not generate the install key: openssl did not return 64 hex characters. Check that openssl works (openssl rand -hex 32) and run this script again."
    return 1
  fi

  # The container reads the key from keys/install.key in the data directory.
  persist_install_key || return 1
  
  print_color "green" "✅ Hot wallet encryption key generated successfully!"
  print_color "blue" "   📁 Key location: $PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME (permissions: 400)"
  print_color "blue" "   🔐 Key strength: 256-bit AES encryption"
  echo
  
  print_color "yellow" "� Critical Information:"
  print_color "gray" "  • Hot wallet private keys are stored in database (encrypted)"
  print_color "gray" "  • This install key decrypts those hot wallet keys"
  print_color "gray" "  • Without this key: hot wallet becomes permanently inaccessible"
  print_color "gray" "  • Database backup alone is insufficient - the key is required"
  print_color "gray" "  • The key lives in the keys folder: $PAYRAM_CORE_DIR/keys"
  echo
  
  print_color "red" "🚨 CRITICAL BACKUP REQUIREMENT:"
  print_color "red" "  • IMMEDIATELY back up the keys folder to secure offline storage"
  print_color "red" "  • Store in multiple secure locations (encrypted USB, safe, etc.)"
  print_color "red" "  • Never store only on this server - hardware failure = key loss"
  print_color "red" "  • Test backup restoration before processing real transactions"
  echo
  
  print_color "blue" "💾 Backup Commands:"
  print_color "gray" "  # Copy the keys folder to secure location (keeps its permissions)"
  print_color "gray" "  sudo cp -rp $PAYRAM_CORE_DIR/keys /path/to/secure/backup/"
  print_color "gray" "  # Or an archive of it"
  print_color "gray" "  sudo tar -czf payram-keys-backup.tar.gz -C $PAYRAM_CORE_DIR keys"
  echo
  
  print_color "green" "📈 Best Practices:"
  print_color "gray" "  • Keep hot wallet balance under \$1,000"
  print_color "gray" "  • Monitor hot wallet activity regularly"
  print_color "gray" "  • Set up automatic cold storage transfers"
  print_color "gray" "  • Test key backup/restore procedures quarterly"
}

# --- OPTIONAL CONTAINER SETTINGS ---
# Settings the installer hands to the container when they are set. Each is
# optional; PayRam uses its own default when it is not passed.
#   PAYRAM_API_LISTEN                     bind host of the API (default 127.0.0.1;
#                                         0.0.0.0 restores the pre-v3.14 behaviour)
#   PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS  allow webhooks to private addresses
#   PAYRAM_GEO_LOOKUP_URL                 IP lookup service
#   POSTGRES_SSLMODE                      TLS of the database connection (a new
#                                         external database: require; bundled: prefer)
#   PGSSLROOTCERT                         CA file inside the container, for a container
#                                         made by hand (tls/db-ca.crt needs no setting)
#   PAYRAM_SETUP_KEY_HASH                 SHA-256 of the setup key (see SETUP KEY); a
#                                         new install sets it itself
# Where a value comes from, first match wins: the environment of this run
# (use `sudo env NAME=value ./setup_payram.sh ...`: plain sudo drops it),
# config.env (saved by every run, so updates and the SSL wizard keep it), the
# existing container (e.g. after a dashboard update). Values go to docker by
# name, never on the command line: a lookup URL can carry a token.
# PAYRAM_SETUP_KEY_HASH must stay in this list: without it, an update or SSL
# change recreates PayRam unlocked, and anyone can create the first account.
PASSTHROUGH_ENV_VARS=(PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS PAYRAM_GEO_LOOKUP_URL PAYRAM_API_LISTEN POSTGRES_SSLMODE PGSSLROOTCERT PAYRAM_SETUP_KEY_HASH)
# The server's own PGSSLROOTCERT is a path on the server, not in the container.
unset PGSSLROOTCERT
# The environment this script was started with: load_configuration sources
# config.env afterwards, which would otherwise overwrite it.
for _name in "${PASSTHROUGH_ENV_VARS[@]}"; do
  printf -v "INVOKED_$_name" '%s' "${!_name:-}"
done
unset _name

# Echo the value of NAME from the existing container's environment (nothing
# when there is no container or it has no such variable).
detect_container_env_value() {
  local name="$1" container="${2:-payram}" line
  payram_container_exists "$container" || return 0
  while IFS= read -r line; do
    case "$line" in
      "$name="*) printf '%s' "${line#*=}"; return 0 ;;
    esac
  done < <(docker inspect --type container "$container" --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null)
  return 0
}

# Succeed when VALUE is an acceptable value for NAME. The character sets
# exclude quotes, $, backticks, backslashes and whitespace: the value is
# written to config.env, which every run sources as root.
is_valid_passthrough_value() {
  local name="$1" value="$2" pattern
  [[ -z "$value" ]] && return 0
  # Length is checked apart from the pattern: a repeat count above 255 is not
  # valid in the regular expressions of macOS.
  (( ${#value} <= 2000 )) || return 1
  case "$name" in
    PAYRAM_API_LISTEN)
      pattern='^[][A-Za-z0-9.:_-]+$' ;;
    PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS)
      pattern='^[][A-Za-z0-9.,:/_*-]+$' ;;
    PAYRAM_GEO_LOOKUP_URL)
      pattern='^https?://[][A-Za-z0-9._~:/?#@%&=+,;{}-]+$' ;;
    POSTGRES_SSLMODE)
      pattern="^(${DATABASE_SSLMODES// /|})$" ;;
    PGSSLROOTCERT)
      pattern='^(system|/[A-Za-z0-9._/-]+)$' ;;
    PAYRAM_SETUP_KEY_HASH)
      pattern='^[0-9a-fA-F]{64}$' ;;
    *)
      return 1 ;;
  esac
  [[ "$value" =~ $pattern ]]
}

# True when a restart is not enough: a setting differs from what the existing
# container runs with (a restart keeps the container's old environment).
passthrough_env_differs_from_container() {
  local name
  for name in "${PASSTHROUGH_ENV_VARS[@]}"; do
    [[ "${!name:-}" == "$(detect_container_env_value "$name")" ]] || return 0
  done
  return 1
}

# Set the optional container settings (see above) and check them. Returns 1
# with an error message when a value is not acceptable; nothing is changed
# before the caller sees that.
resolve_passthrough_env() {
  local name invoked value
  for name in "${PASSTHROUGH_ENV_VARS[@]}"; do
    invoked="INVOKED_$name"
    if [[ -n "${!invoked:-}" ]]; then
      printf -v "$name" '%s' "${!invoked}"
    elif [[ -z "${!name+x}" || ( "$name" == PAYRAM_API_LISTEN && -z "${!name}" ) ]]; then
      # Not in this run's environment and no line in config.env: an install
      # that predates the setting keeps what its container already runs with.
      # (An empty PAYRAM_API_LISTEN means "not decided", so it is read from the
      # container too; to opt out of the carry set it to 127.0.0.1.)
      printf -v "$name" '%s' "$(detect_container_env_value "$name")"
    fi
    value="${!name:-}"
    if ! is_valid_passthrough_value "$name" "$value"; then
      if [[ "$name" == POSTGRES_SSLMODE ]]; then
        log "ERROR" "POSTGRES_SSLMODE must be one of: $DATABASE_SSLMODES"
      elif [[ "$name" == PAYRAM_SETUP_KEY_HASH ]]; then
        log "ERROR" "PAYRAM_SETUP_KEY_HASH must be the SHA-256 of your setup key: 64 characters, 0-9 and a-f. It is never the key itself"
      else
        log "ERROR" "$name has a value this installer does not accept (allowed: letters, digits and . : _ - and, for the URL, the usual URL characters; no quotes, spaces or \$)"
      fi
      return 1
    fi
  done
  return 0
}

# Configuration file management
# VALUE as it stands between double quotes in config.env, which every run reads
# as shell code: a database password may hold any of these characters, and a
# value read from a container must never become a command.
config_value() { printf '%s' "$1" | sed 's/[\\"$`]/\\&/g'; }

save_configuration() {
  local config_file="$PAYRAM_INFO_DIR/config.env"
  
  log "INFO" "Saving configuration to $config_file..."
  
  # Create directory with proper permissions
  mkdir -p "$PAYRAM_INFO_DIR"
  
  # Write configuration with restrictive permissions.
  # RETAINED_PORTS uses ${VAR-default}, not ${VAR:-default}: an empty value
  # set by build_publish_args is a decision to publish nothing and is kept.
  # config.env stops carrying the install key once keys/install.key holds it
  # (every start saves it there first). Until then, e.g. on the first save of
  # an update, the key stays so nothing is lost if the run stops half-way.
  local saved_install_key=""
  if [[ ! -s "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME" ]]; then
    saved_install_key="${AES_KEY:-}"
  fi
  umask 077
  cat > "$config_file.partial" << EOL || return 1
# PayRam Configuration - Generated $(date)
# Do not edit manually unless you know what you are doing

# Container Configuration
IMAGE_TAG="$(config_value "${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}")"
NETWORK_TYPE="$(config_value "${NETWORK_TYPE:-mainnet}")"
SERVER="$(config_value "${SERVER:-PRODUCTION}")"
# Install key: kept here only until it is saved in
# $PAYRAM_CORE_DIR/keys/install.key (the keys folder; back it up).
AES_KEY="$(config_value "$saved_install_key")"

# Optional container settings (empty = PayRam default)
PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS="$(config_value "${PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS:-}")"
PAYRAM_GEO_LOOKUP_URL="$(config_value "${PAYRAM_GEO_LOOKUP_URL:-}")"
PAYRAM_API_LISTEN="$(config_value "${PAYRAM_API_LISTEN:-}")"

# SHA-256 of the setup key: until the first account exists, only the holder of
# the key can create it. After that it plays no part. Never the key itself.
PAYRAM_SETUP_KEY_HASH="$(config_value "${PAYRAM_SETUP_KEY_HASH:-}")"

# Published host ports retained across updates (space-separated
# host:container[/proto] tokens). Set from the install-time port mapping;
# extra ports detected on an existing container are preserved here forever.
# Empty means publish no ports (the container only ever published the
# database port).
RETAINED_PORTS="$(config_value "${RETAINED_PORTS-${PRIMARY_PORT_MAPPING:-80:80}}")"

# Database Configuration
DB_HOST="$(config_value "${DB_HOST:-localhost}")"
DB_PORT="$(config_value "${DB_PORT:-5432}")"
DB_NAME="$(config_value "${DB_NAME:-payram}")"
DB_USER="$(config_value "${DB_USER:-payram}")"
DB_PASSWORD="$(config_value "${DB_PASSWORD:-}")"
POSTGRES_SSLMODE="$(config_value "${POSTGRES_SSLMODE:-prefer}")"
PGSSLROOTCERT="$(config_value "${PGSSLROOTCERT:-}")"

# SSL Configuration
SSL_CERT_PATH="$(config_value "${SSL_CERT_PATH:-}")"
SSL_MODE="$(config_value "${SSL_MODE:-}")"

# System Information
OS_FAMILY="$(config_value "$OS_FAMILY")"
OS_DISTRO="$(config_value "$OS_DISTRO")"
ORIGINAL_USER="$(config_value "$ORIGINAL_USER")"
PAYRAM_HOME="$(config_value "$PAYRAM_HOME")"
EOL
  
  # Set proper ownership and permissions
  chmod 600 "$config_file.partial"
  if [[ "$ORIGINAL_USER" != "root" ]]; then
    chown "$ORIGINAL_USER:$(id -gn "$ORIGINAL_USER")" "$config_file.partial"
  fi
  # In one step, so a power loss never leaves half a file.
  mv -f "$config_file.partial" "$config_file" || return 1
  
  log "SUCCESS" "Configuration saved with secure permissions (600)"
}

load_configuration() {
  local config_file="$PAYRAM_INFO_DIR/config.env"
  
  if [[ ! -f "$config_file" ]]; then
    log "ERROR" "Configuration file not found: $config_file"
    return 1
  fi
  
  log "INFO" "Loading configuration from $config_file..."
  source "$config_file"
  
  # Validate required variables
  local required_vars=("IMAGE_TAG" "DB_HOST" "DB_PORT" "DB_NAME" "DB_USER" "DB_PASSWORD")
  for var in "${required_vars[@]}"; do
    if [[ -z "${!var}" ]]; then
      log "ERROR" "Required configuration variable $var is missing or empty"
      return 1
    fi
  done
  
  resolve_install_key
  resolve_passthrough_env || return 1
  # A config.env (and container) with no saved mode keeps what this script
  # always passed before 3.15.
  POSTGRES_SSLMODE="${POSTGRES_SSLMODE:-prefer}"

  log "SUCCESS" "Configuration loaded successfully"
  return 0
}

# Get domain name from SSL_CERT_PATH (e.g. /etc/letsencrypt/live/pay.example.com → pay.example.com)
get_current_ssl_domain() {
  if [[ -n "${SSL_CERT_PATH:-}" ]]; then
    basename "${SSL_CERT_PATH%/}"
  else
    echo ""
  fi
}

# Update SSL fields in memory then persist full config to disk
update_ssl_in_config() {
  local new_ssl_cert_path="$1"
  local new_ssl_mode="$2"
  SSL_CERT_PATH="$new_ssl_cert_path"
  SSL_MODE="$new_ssl_mode"
  save_configuration
  log "SUCCESS" "SSL configuration saved — mode=${SSL_MODE:-none} path=${SSL_CERT_PATH:-empty}"
}

# --- CONTAINER LIFECYCLE MANAGEMENT ---

# Docker image validation
validate_docker_tag() {
  local tag_to_check="$1"
  log "INFO" "Validating Docker tag: $tag_to_check..."
  
  # Use Docker Hub API to check if tag exists
  if curl -s "https://registry.hub.docker.com/v2/repositories/payramapp/payram/tags/$tag_to_check/" | grep -q '"name"' 2>/dev/null; then
    log "SUCCESS" "Docker tag '$tag_to_check' is valid"
    return 0
  else
    log "ERROR" "Docker tag '$tag_to_check' not found in repository"
    return 1
  fi
}

# --- PORT MAPPING + RETENTION ---
# A fresh install's published ports are decided by where TLS terminates
# (see configure_port_mapping): internal TLS (certbot/custom certs) →
# "80:80 443:443"; external/no-SSL → "<host>:80" with an operator-chosen
# host port. That choice is captured in PRIMARY_PORT_MAPPING at install time.
#
# An existing install being UPDATED may also have extra/legacy ports
# published on its container (e.g. 8080, 8443, or operator-added custom
# ports). Recreating the container would silently drop those, so
# we detect whatever the live container already publishes, union it with
# the install-time mapping, and persist the result (RETAINED_PORTS) so it
# is kept on every future update — even after the original container is
# gone.

# Set by configure_port_mapping at install time as one or more
# space-separated "<host>:<container>" tokens (e.g. "80:80 443:443" for
# internal TLS, "80:80" or "8090:80" for external). Empty during updates
# — the mapping is then recovered from RETAINED_PORTS / the live container.
PRIMARY_PORT_MAPPING=""

# Last-resort fallback for the update path: used only when there is NO
# saved RETAINED_PORTS in config.env AND no container to read ports from
# (e.g. an old install whose container was already removed). Matches the
# historical production port set so an existing deployment is never
# updated into having fewer ports than it had. Never reached on a fresh
# install, where PRIMARY_PORT_MAPPING is always set.
# 5432 is left out on purpose: see DATABASE_CONTAINER_PORT below.
# 8080 (the API) is here only for installs that already had it; a new install
# never publishes it, and from v3.14 the API listens on loopback inside the
# container unless PAYRAM_API_LISTEN says otherwise.
LEGACY_FALLBACK_PORTS=("80:80" "443:443" "8080:8080" "8443:8443")

# The bundled PostgreSQL's port inside the container. Installs made before
# 28 May 2026 published it on every interface, and the bundled database
# accepted the shared default password from anywhere, so the payments
# database was open to the internet. Nothing outside the container needs
# it (backups use `docker exec -u postgres payram pg_dump -d payram`), and images released before
# the bundled database was limited to localhost still accept that password
# from anywhere, so updates drop any mapping to it instead of carrying it
# forward.
DATABASE_CONTAINER_PORT="5432"

# True when a "[ip:]host:container[/proto]" token maps to the bundled
# database: the container port is the last ":" field, without "/proto".
is_database_mapping() {
  local container_port="${1##*:}"
  container_port="${container_port%%/*}"
  [[ "$container_port" == "$DATABASE_CONTAINER_PORT" ]]
}

# True when the existing payram container publishes the database port.
publishes_database_port() {
  local token
  while IFS= read -r token; do
    is_database_mapping "$token" && return 0
  done < <(detect_container_published_ports)
  return 1
}

# The API's port inside the container. From v3.14 the API listens on
# 127.0.0.1 unless PAYRAM_API_LISTEN says otherwise; a published 8080 then
# reaches nothing.
API_CONTAINER_PORT="8080"
API_LISTEN_CARRIED=false

# True when the container about to be created publishes the API port (8080). It
# reads PUBLISH_ARGS, the one list of ports that `docker run` gets: saved ports,
# the running container's ports and, when there are none, the legacy fallback set
# (which includes 8080). Call it after build_publish_args.
publishes_api_port() {
  local token
  for token in ${PUBLISH_ARGS[@]+"${PUBLISH_ARGS[@]}"}; do
    [[ "$token" == --publish ]] && continue
    [[ "${token%/tcp}" == *:"$API_CONTAINER_PORT" || "${token%/tcp}" == "$API_CONTAINER_PORT" ]] && return 0
  done
  return 1
}

# The version the existing install ran BEFORE this update chose a target
# (x.y.z, or empty when it cannot be told). Set by remember_previous_image_version.
PREVIOUS_IMAGE_VERSION=""

# Record what the install runs now: the existing container's image (label first,
# then a numeric tag), else the version config.env recorded. Call it once
# sync_image_tag_from_container has made IMAGE_TAG current and before the target
# is chosen, and before a download can move a tag such as latest.
remember_previous_image_version() {
  local ref
  ref="$(detect_container_image)"
  [[ -n "$ref" ]] || ref="payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  PREVIOUS_IMAGE_VERSION="$(payram_image_version "$ref")"
}

# The one rule for the API's listen address, the same in payram-updater: v3.14
# answers on 127.0.0.1 only unless PAYRAM_API_LISTEN says otherwise, so an install
# that publishes 8080 would go dead when it moves to v3.14. It keeps working:
# PAYRAM_API_LISTEN=0.0.0.0 is set (with a notice) if and only if the OLD image is
# below 3.14, the NEW image is 3.14 or newer (label, then tag), the container to
# be created publishes 8080, and PAYRAM_API_LISTEN is empty. An install already
# on 3.14 or newer is never changed (one that closed 8080 stays closed), and a
# new install publishes no 8080 and keeps the loopback default. Call it once the
# target image is known (and, for a label, local); saving config.env keeps the
# value from then on.
carry_api_listen_for_published_api() {
  [[ -z "${PAYRAM_API_LISTEN:-}" ]] || return 0
  [[ -n "$PREVIOUS_IMAGE_VERSION" ]] && version_predates_security_release "$PREVIOUS_IMAGE_VERSION" || return 0
  image_has_security_release "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}" || return 0
  publishes_api_port || return 0
  PAYRAM_API_LISTEN="0.0.0.0"
  if [[ "$API_LISTEN_CARRIED" != true ]]; then
    API_LISTEN_CARRIED=true
    log "WARN" "This install publishes port 8080, so PAYRAM_API_LISTEN=0.0.0.0 is kept (v3.14 otherwise answers on 127.0.0.1 only). To close it: drop the 8080 mapping or set PAYRAM_API_LISTEN=127.0.0.1 in $PAYRAM_INFO_DIR/config.env (this script keeps every port the running container publishes, so the setting is the way to close it here). The dashboard's security card shows 'API port open' for this, with the same instructions to close it."
  fi
}

# Decide the install-time host port mapping based on where TLS terminates.
# This keys off SSL_CERT_PATH (NOT SSL_MODE): certbot and custom certs both
# set SSL_CERT_PATH and terminate TLS inside the container on 443, whereas
# external/no-SSL leaves it empty and serves plain HTTP on 80.
#
#   Internal TLS (SSL_CERT_PATH set) → fixed "80:80 443:443", no prompt:
#       443 serves HTTPS, 80 gives the http→https redirect. 80/443 are
#       dictated by the protocol (and certbot's ACME), so we don't ask.
#   External / no SSL (SSL_CERT_PATH empty) → prompt for a host port that
#       maps to container 80 (plain HTTP). Default 80 (Cloudflare forwards
#       there); an operator fronting their own nginx may pick another.
# Sets PRIMARY_PORT_MAPPING to a space-separated list of host:container tokens.
configure_port_mapping() {
  local host_port

  if [[ -n "${SSL_CERT_PATH:-}" ]]; then
    # Internal TLS — both ports required, no prompt.
    if ! is_port_free 80 || ! is_port_free 443; then
      print_color "red" "❌ Ports 80 and 443 must both be free for an SSL install."
      print_color "yellow" "💡 Find what's using them: sudo lsof -i :80 -i :443"
      exit 1
    fi
    PRIMARY_PORT_MAPPING="80:80 443:443"
    log "INFO" "Port mapping set to $PRIMARY_PORT_MAPPING (internal TLS)"
    return 0
  fi

  # External / no SSL — PayRam serves plain HTTP on container port 80.
  echo
  print_color "bold" "🔌 Port Mapping"
  print_color "gray" "  PayRam serves HTTP on container port 80."
  print_color "gray" "  Press Enter to publish on host port 80, or enter a different host"
  print_color "gray" "  port (e.g. if your own reverse proxy fronts PayRam on another port)."
  echo

  while true; do
    if [[ "$UNATTENDED" == true ]]; then
      host_port=80
      if ! is_port_free 80; then
        log "ERROR" "Port 80 is already in use by another service"
        exit 1
      fi
    else
      read -e -p "Host port [80]: " host_port
    fi
    host_port="${host_port:-80}"
    if [[ ! "$host_port" =~ ^[0-9]+$ ]] || (( host_port < 1 || host_port > 65535 )); then
      print_color "red" "Invalid port. Enter a number between 1 and 65535."
      continue
    fi
    if ! is_port_free "$host_port"; then
      print_color "red" "❌ Port $host_port is already in use by another service. Choose another."
      continue
    fi
    break
  done

  PRIMARY_PORT_MAPPING="${host_port}:80"
  log "INFO" "Port mapping set to $PRIMARY_PORT_MAPPING"
}

# Echo the host:container[/proto] mappings currently published by the
# running OR stopped `payram` container, one per line. A bind IP is
# preserved (e.g. 127.0.0.1:5432:5432/tcp) so a loopback-only mapping
# is never widened to all interfaces. The default /tcp proto is
# stripped so the tokens dedupe cleanly against the install-time mapping.
# Silent (no output) when no container exists.
detect_container_published_ports() {
  local container="${1:-payram}"
  payram_container_exists "$container" || return 0
  docker inspect --type container "$container" --format \
    '{{range $p, $conf := .HostConfig.PortBindings}}{{range $conf}}{{if .HostPort}}{{if and .HostIp (ne .HostIp "0.0.0.0")}}{{.HostIp}}:{{end}}{{.HostPort}}:{{$p}}{{println}}{{end}}{{end}}{{end}}' \
    2>/dev/null \
    | sed 's#/tcp$##' \
    | sort -u
}

# True when the container (default: payram) exists, running or stopped.
payram_container_exists() {
  docker inspect --type container "${1:-payram}" >/dev/null 2>&1
}

# Echo the image reference the existing `payram` container (running or
# stopped) was created from, e.g. payramapp/payram:3.10.0. Silent when there
# is no container.
detect_container_image() {
  docker inspect --type container payram --format '{{.Config.Image}}' 2>/dev/null || true
}

# Echo the version tag of a payramapp/payram image reference: "3.10.0" for
# payramapp/payram:3.10.0 or docker.io/payramapp/payram:3.10.0@sha256:...
# Silent for a reference this script cannot recreate the container from: a
# digest-only one, an image ID, a bare repository, or another repository.
payram_image_tag() {
  local image="${1%%@*}" repo tag
  if [[ "$image" != *:* ]]; then
    return 0
  fi
  repo="${image%:*}"
  tag="${image##*:}"
  repo="${repo#docker.io/}"
  repo="${repo#index.docker.io/}"
  # Only a well-formed docker tag is used: it is saved to config.env, which
  # every run sources as root.
  if [[ "$repo" == "payramapp/payram" && "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
    echo "$tag"
  fi
  return 0
}

# Make IMAGE_TAG the version PayRam actually runs and save it at once, before
# anything is stopped or removed. Dashboard updates (payram-updater) replace
# the container without writing config.env, so its IMAGE_TAG can be older
# than the running version; taken as "current", it would recreate PayRam on
# an older version, over a database the newer version already migrated.
# config.env's IMAGE_TAG is used only when there is no container or its
# image has no payramapp/payram version tag. Call it after
# build_publish_args: save_configuration also writes RETAINED_PORTS, which
# must hold the container's real ports by then.
sync_image_tag_from_container() {
  local image container_tag
  image="$(detect_container_image)"
  if [[ -z "$image" ]]; then
    return 0
  fi
  container_tag="$(payram_image_tag "$image")"
  if [[ -z "$container_tag" ]]; then
    log "WARN" "The PayRam container runs $image, which has no payramapp/payram version tag; using $IMAGE_TAG from config.env as the current version"
    return 0
  fi
  if [[ "$container_tag" == "$IMAGE_TAG" ]]; then
    return 0
  fi
  log "WARN" "config.env recorded PayRam $IMAGE_TAG, but the container runs $container_tag (for example after an update from the dashboard). Using $container_tag as the current version and saving it to config.env."
  IMAGE_TAG="$container_tag"
  save_configuration
}

# Populate the global PUBLISH_ARGS array (the docker `--publish` flags
# for `docker run`) by unioning, in precedence order and deduping by the
# whole token:
#   1. PRIMARY_PORT_MAPPING — the install-time host:container choice
#   2. RETAINED_PORTS from config.env — survive forever once recorded
#   3. ports the live/stopped container currently publishes
# Mappings to the database port are dropped (see DATABASE_CONTAINER_PORT).
# Only when no source holds any mapping at all (an update with no saved
# ports and no readable container) does it fall back to
# LEGACY_FALLBACK_PORTS. If mappings were found but every one was the
# database port, it publishes nothing: the fallback would open web ports the
# container never published. The result is written back to RETAINED_PORTS
# so save_configuration persists it for all future updates; an empty saved
# RETAINED_PORTS keeps "publish nothing" on the next update too. MUST be
# called BEFORE the existing container is removed (docker rm), otherwise
# detection finds nothing.
build_publish_args() {
  local token seen=" " has_saved_ports=false
  local all=() retained=()
  PUBLISH_ARGS=()
  # A RETAINED_PORTS line in config.env, even an empty one, is a saved
  # decision; an install made before June 2026 has no line at all.
  if [[ -n "${RETAINED_PORTS+set}" ]]; then
    has_saved_ports=true
  fi
  RETAINED_PORTS="${RETAINED_PORTS:-}"

  # PRIMARY_PORT_MAPPING may hold one OR more space-separated tokens (e.g.
  # "80:80 443:443" for an internal-TLS install), so word-split it.
  for token in ${PRIMARY_PORT_MAPPING:-}; do all+=("$token"); done
  for token in $RETAINED_PORTS; do all+=("$token"); done
  while IFS= read -r token; do
    [[ -n "$token" ]] && all+=("$token")
  done < <(detect_container_published_ports)

  # ${all[@]+...} guard: iterating an empty array under `set -u` errors on
  # bash < 4.4 (incl. macOS bash 3.2). Expands to nothing when empty.
  for token in ${all[@]+"${all[@]}"}; do
    if is_database_mapping "$token"; then
      log "WARN" "No longer publishing $token: the PayRam database is only reachable from inside the container"
      continue
    fi
    case "$seen" in
      *" $token "*) ;;
      *)
        seen+="$token "
        PUBLISH_ARGS+=("--publish" "$token")
        retained+=("$token")
        ;;
    esac
  done

  if [[ ${#PUBLISH_ARGS[@]} -eq 0 ]]; then
    if [[ ${#all[@]} -gt 0 ]]; then
      log "WARN" "Publishing no ports: the only port this container published was the database port, which is no longer published. To reach PayRam from this host, add a web port such as 80:80 to RETAINED_PORTS in $PAYRAM_INFO_DIR/config.env and run the update again."
    elif [[ "$has_saved_ports" == true ]]; then
      log "WARN" "Publishing no ports: RETAINED_PORTS in $PAYRAM_INFO_DIR/config.env is empty (saved when the only published port was the database port). Add a web port such as 80:80 there to publish one."
    else
      # Safety net: nothing saved and no container to read from. Fall back
      # to the historical production port set (see LEGACY_FALLBACK_PORTS)
      # rather than guessing a single port, so an existing install is never
      # updated into fewer ports than it had.
      for token in "${LEGACY_FALLBACK_PORTS[@]}"; do
        PUBLISH_ARGS+=("--publish" "$token")
        retained+=("$token")
      done
    fi
  fi

  # ${retained[*]:-}: an empty array under `set -u` is an error on bash < 4.4.
  RETAINED_PORTS="${retained[*]:-}"
  if [[ -n "$RETAINED_PORTS" ]]; then
    log "INFO" "Publishing ports: $RETAINED_PORTS"
  fi
}

# Download payramapp/payram:$IMAGE_TAG, showing progress and any error docker
# reports. Returns non-zero when the download fails.
pull_payram_image() {
  local image="payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  log "INFO" "Pulling PayRam image: $image..."
  echo
  print_color "blue" "📥 Downloading Docker image..."
  print_color "gray" "   This may take several minutes depending on your connection"
  echo

  # Pull with progress monitoring
  if ! docker pull "$image" 2>&1 | while IFS= read -r line; do
    if [[ "$line" =~ Pulling|Downloading|Extracting|Pull\ complete ]]; then
      echo "   $line"
    elif [[ "$line" =~ Status:.*Downloaded ]]; then
      print_color "green" "   ✅ Download completed successfully"
    elif [[ "$line" == *rror* || "$line" == *denied* ]]; then
      echo "   $line"
    fi
  done; then
    log "ERROR" "Failed to pull Docker image $image"
    return 1
  fi
  echo
}

# Delete the local payramapp/payram images, except KEEP_IMAGE when one is
# given (the image the new container runs). Best effort: a failure here
# never fails an install or update.
remove_payram_images() {
  local keep_image="${1:-}" keep_id="" id
  if [[ -n "$keep_image" ]]; then
    keep_id="$(docker image inspect --format '{{.Id}}' "$keep_image" 2>/dev/null)" || return 0
  fi
  docker images --no-trunc --filter=reference='payramapp/payram' -q 2>/dev/null | sort -u | while IFS= read -r id; do
    if [[ -n "$id" && "$id" != "$keep_id" ]]; then
      docker rmi -f "$id" >/dev/null 2>&1 || true
    fi
  done || true
}

# Start the payram container from payramapp/payram:$IMAGE_TAG with the saved
# settings and the ports in PUBLISH_ARGS (see build_publish_args). Every
# install, update and reconfigure starts the container here.
run_payram_container() {
  local vol_postgres vol_logs
  # macOS: postgres uses a named volume (VirtioFS ownership conflict); Linux: bind mount
  if [[ "$OS_FAMILY" == "macos" ]]; then
    vol_postgres="payram-postgres-data:/var/lib/payram/db/postgres"
  else
    vol_postgres="$PAYRAM_CORE_DIR/db/postgres:/var/lib/payram/db/postgres"
  fi
  vol_logs="$PAYRAM_CORE_DIR/log/supervisord:/var/log"

  # The install key is in keys/install.key, which the container reads.
  persist_install_key || return 1

  # Redis runs as its own user and must be able to enter /var/log. Made under a
  # strict umask it is closed to it, and v3.14 then never starts. PayRam's own user
  # can write in log/, so a link of its making there is not followed; one that
  # root or the person who installed PayRam made is.
  local logs="$PAYRAM_CORE_DIR/log/supervisord"
  if [[ "$OS_FAMILY" != macos && -L "$logs" && -n "$(find "$logs" -maxdepth 0 ! -user root ! -user "$ORIGINAL_USER")" ]]; then
    log "WARN" "Removing the link $logs; PayRam's logs go to a folder there"
    rm -f "$logs"
  fi
  mkdir -p "$logs"
  [[ -L "$logs" ]] || chmod a+x "$logs"

  # Secrets and optional settings go to docker by name (-e NAME), with the
  # value in docker's environment, so they never appear in `ps` (the database
  # password of an external database is one of them). AES_KEY is
  # handed over only when install_key_env_needed says so (an image older
  # than v3.14); a v3.14 image reads keys/install.key and is never given it.
  local env_args=() name
  if install_key_env_needed; then
    env_args+=(-e AES_KEY)
  fi
  for name in "${PASSTHROUGH_ENV_VARS[@]}"; do
    if [[ -n "${!name:-}" ]]; then
      env_args+=(-e "$name")
    fi
  done

  # The subshell exports the values for this one docker call only.
  # ${PUBLISH_ARGS[@]+...}: PUBLISH_ARGS is empty when no port is published,
  # and an empty array under `set -u` is an error on bash < 4.4 (incl. macOS
  # bash 3.2). The same goes for env_args.
  (
    for name in "${PASSTHROUGH_ENV_VARS[@]}"; do
      if [[ -n "${!name:-}" ]]; then export "$name"; fi
    done
    if install_key_env_needed; then export AES_KEY; fi
    wait_for_port_80
    # The bundled database's login password is made inside the container (the
    # keys folder's db.password) and core reads that first. POSTGRES_PASSWORD is
    # still passed: core falls back to it when the keys folder cannot be made
    # (root-fallback mode, e.g. a macOS bind mount), where the login keeps
    # payram123, and an external database needs it. Images older than 3.14 need it too.
    export POSTGRES_PASSWORD="$DB_PASSWORD"
    docker run -d \
      --name payram \
      --restart unless-stopped \
      ${PUBLISH_ARGS[@]+"${PUBLISH_ARGS[@]}"} \
      ${env_args[@]+"${env_args[@]}"} \
      -e BLOCKCHAIN_NETWORK_TYPE="$NETWORK_TYPE" \
      -e SERVER="$SERVER" \
      -e POSTGRES_HOST="$DB_HOST" \
      -e POSTGRES_PORT="$DB_PORT" \
      -e POSTGRES_DATABASE="$DB_NAME" \
      -e POSTGRES_USERNAME="$DB_USER" \
      -e POSTGRES_PASSWORD \
      -e SSL_CERT_PATH="$SSL_CERT_PATH" \
      -e PAYMENTS_APP_SERVER_URL="https://x.payram.com" \
      -v "$PAYRAM_CORE_DIR":/root/payram \
      -v "$vol_logs" \
      -v "$vol_postgres" \
      -v /etc/letsencrypt:/etc/letsencrypt:ro \
      "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  )
}

# Container deployment
deploy_payram_container() {
  show_progress 10 10 "Deploying PayRam container..."

  # Capture any ports the existing container already publishes BEFORE it
  # is removed, so re-running install never drops them.
  build_publish_args
  
  # Generate AES key if not exists
  if [[ -z "$AES_KEY" ]]; then
    generate_aes_key || return 1
  fi
  
  # Validate Docker tag
  if ! validate_docker_tag "${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"; then
    log "ERROR" "Cannot proceed with invalid Docker tag"
    return 1
  fi
  
  # Check for existing container
  if docker ps --filter "name=^payram$" --filter "status=running" --format "{{.Names}}" | grep -q "payram"; then
    log "WARN" "PayRam container is already running"
    docker ps --filter "name=payram"
    return 0
  fi
  
  # Remove stopped container if exists
  if docker ps -a --filter "name=^payram$" --format "{{.Names}}" | grep -q "payram"; then
    log "INFO" "Removing existing stopped PayRam container..."
    docker rm -v payram &>/dev/null || true
  fi
  
  if ! pull_payram_image; then
    return 1
  fi

  # After the download, so it reuses the layers of an image that is already here.
  log "INFO" "Cleaning up old PayRam images..."
  remove_payram_images "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"

  # Before the folders below: with them, the next run takes this for a finished install.
  if ! check_database_with_new_image new-install; then
    rmdir "$PAYRAM_CORE_DIR/log" 2>/dev/null || true
    return 1
  fi

  # Before the first start, so there is no moment when a stranger can sign up,
  # and before the folders below, so a failure leaves nothing half made.
  # A key someone made themselves (PAYRAM_SETUP_KEY_HASH) is used as it is.
  local setup_key=""
  if [[ -z "${PAYRAM_SETUP_KEY_HASH:-}" ]] && image_may_check_setup_key; then
    if ! { setup_key="$(new_random_setup_key)" && PAYRAM_SETUP_KEY_HASH="$(setup_key_hash "$setup_key")"; }; then
      rmdir "$PAYRAM_CORE_DIR/log" 2>/dev/null || true
      return 1
    fi
  fi

  # Create data directories (macOS: only log dir needed; postgres uses a named volume)
  if [[ "$OS_FAMILY" == "macos" ]]; then
    mkdir -p "$PAYRAM_CORE_DIR"/log/supervisord
  else
    mkdir -p "$PAYRAM_CORE_DIR"/{log/supervisord,db/postgres}
  fi
  if [[ "$ORIGINAL_USER" != "root" ]]; then
    # Not the keys folder: it stays with root (and, inside the container,
    # the key group) so only PayRam and root can read the install key.
    find "$PAYRAM_CORE_DIR" -path "$PAYRAM_CORE_DIR/keys" -prune -o \
      -exec chown -h "$ORIGINAL_USER:$(id -gn "$ORIGINAL_USER")" {} +
  fi

  # Before the start: if that fails, --update goes on from here.
  save_configuration || return 1
  if [[ -n "$setup_key" ]]; then save_setup_key "$setup_key" || return 1; fi

  log "INFO" "Starting PayRam container..."
  # The running check below reports a container that did not start.
  run_payram_container || true

  # Verify deployment
  sleep 5
  if docker ps --filter name=payram --filter status=running --format '{{.Names}}' | grep -wq '^payram$'; then
    log "SUCCESS" "PayRam container deployed successfully!"
    
    # Perform health check
    if perform_health_check; then
      log "SUCCESS" "PayRam application is healthy and ready!"
    else
      log "WARN" "Container started but health check failed - may need time to initialize"
    fi
    
    return 0
  else
    log "ERROR" "PayRam container failed to start"
    log "INFO" "Check logs with: docker logs payram"
    return 1
  fi
}

# True when PayRam answers on its health endpoint. Asked from INSIDE the container,
# so we don't care what host port was published or whether it's behind a custom
# mapping. nginx serves on 443 (HTTPS) when SSL_CERT_PATH is set, and only on 80
# (HTTP) when it is empty or its certificate files are gone: both count. The image
# ships wget (not curl); -S prints the status line on stderr, which we match for
# "HTTP/... 200". payram_answers CONTAINER https: only HTTPS counts.
payram_answers() {
  local container="${1:-payram}" scheme schemes="http"
  if [[ -n "${SSL_CERT_PATH:-}" ]]; then schemes="${2:-https http}"; fi
  for scheme in $schemes; do
    if docker exec "$container" wget -q -O /dev/null -S --no-check-certificate "$scheme://localhost/api/v1/health" 2>&1 | grep -q "HTTP/.* 200"; then return 0; fi
  done
  return 1
}

# wait_until_payram_answers MINUTES [CONTAINER]: the patient check behind the decision to keep
# a new version or go back. A large database can migrate for minutes, and a line
# with "error" in the log proves nothing, so only the health endpoint counts. A
# container that keeps crashing is given up early: PayRam is offline meanwhile.
wait_until_payram_answers() {
  local tries=$(( $1 * 12 )) container="${2:-payram}" restarts_before restarts
  restarts_before="$(docker inspect --format '{{.RestartCount}}' "$container" 2>/dev/null || true)"
  while (( tries > 0 )); do
    if payram_answers "$container"; then return 0; fi
    restarts="$(docker inspect --format '{{.RestartCount}}' "$container" 2>/dev/null || true)"
    if (( ${restarts:-0} - ${restarts_before:-0} >= 5 )); then return 1; fi
    sleep "${HEALTH_POLL_SECONDS:-5}"
    tries=$((tries - 1))
  done
  return 1
}

# Health check function
perform_health_check() {
  echo
  print_color "blue" "🏥 Performing application health check..."
  
  local max_attempts=6
  local attempt=1
  local wait_time=10
  
  while [[ $attempt -le $max_attempts ]]; do
    print_color "yellow" "   Attempt $attempt/$max_attempts: Checking application status..."
    
    # Check if container is still running
    if ! docker ps --filter name=payram --filter status=running --format '{{.Names}}' | grep -wq '^payram$'; then
      print_color "red" "   ❌ Container stopped unexpectedly"
      return 1
    fi
    
    # Check container logs for successful startup indicators
    local logs=$(docker logs payram 2>&1 | tail -20)
    
    # Look for positive indicators in logs
    if echo "$logs" | grep -qi "server.*start\|ready\|listening\|started\|running"; then
      print_color "green" "   ✅ Application startup detected in logs"

      if payram_answers; then
        print_color "green" "   ✅ Health endpoint /api/v1/health returned 200 OK"
        print_color "green" "   🎉 Health check passed - PayRam is healthy!"
        echo
        return 0
      else
        print_color "yellow" "   ⚠️  Application starting but /api/v1/health not ready yet..."
      fi
    elif echo "$logs" | grep -qi "error\|failed\|exception\|fatal"; then
      print_color "red" "   ❌ Error detected in application logs"
      print_color "gray" "   Last few log lines:"
      echo "$logs" | tail -5 | sed 's/^/      /'
      echo
      return 1
    else
      print_color "yellow" "   ⏳ Application still initializing..."
    fi
    
    if [[ $attempt -lt $max_attempts ]]; then
      print_color "gray" "   Waiting ${wait_time}s before next check..."
      sleep $wait_time
    fi
    
    ((attempt++))
  done
  
  print_color "yellow" "   ⚠️  Health check timeout - application may still be starting"
  print_color "gray" "   You can check status later with: docker logs payram"
  echo
  return 1
}

# --- SETUP KEY ---
# Without a setup key, whoever opens a new server's sign-up page first becomes
# its owner. A new install makes a key (pr_setup_ + 43 base64url characters) and
# gives PayRam only its SHA-256, PAYRAM_SETUP_KEY_HASH, before the first start.
# Until the first account exists, sign-up needs the key: the link
# <address>/signup#setup=<key> (a browser never sends what follows the #), or
# the PayRam-Setup-Key header. The key is kept in setup-key next to config.env
# (mode 600, outside the folder the container sees) and deleted by the first run
# that finds the account. It is never logged and never on a command line.
# (payram-core: docs/features/agent-keys.md, "Install")
SETUP_KEY_FILE_NAME="setup-key"
# The key --new-setup-key made, until PayRam runs with it (see read_setup_key).
NEXT_SETUP_KEY_FILE_NAME="setup-key.next"
# How long the end of a run waits for PayRam's first start before it reports.
SETUP_KEY_WAIT_MINUTES=3

# False for an image known to be older than 3.14.0: it does not know the setup
# key. One whose version cannot be told may know it; report_setup_key asks it.
image_may_check_setup_key() {
  local version
  version="$(payram_image_version "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}")"
  [[ -z "$version" ]] || ! version_predates_security_release "$version"
}

# Echo a new setup key (256 random bits).
new_random_setup_key() {
  local random
  random="$(openssl rand -base64 32 2>/dev/null | tr '+/' '-_' | tr -d '=\n')" || random=""
  if [[ ! "$random" =~ ^[A-Za-z0-9_-]{43}$ ]]; then
    log "ERROR" "Could not make a setup key. Check that openssl works (openssl rand -base64 32) and run this again." >&2
    return 1
  fi
  printf 'pr_setup_%s' "$random"
}

# Echo the SHA-256 of KEY in hex, as PayRam computes it, or fail and say why.
# Callers must refuse an empty result: PayRam without a hash is open to anyone.
setup_key_hash() {
  local hash
  hash="$(printf '%s' "$1" | openssl dgst -sha256 2>/dev/null | awk '{print $NF}')" || hash=""
  if [[ ! "$hash" =~ ^[0-9a-f]{64}$ ]]; then
    log "ERROR" "Could not make the setup key's SHA-256. Check that openssl works (echo test | openssl dgst -sha256) and run this again." >&2
    return 1
  fi
  printf '%s' "$hash"
}

# save_setup_key KEY [FILE NAME]: for --show-setup-key, in one step and readable by
# the installing user only.
save_setup_key() {
  local file="$PAYRAM_INFO_DIR/${2:-$SETUP_KEY_FILE_NAME}" tmp
  if ! (
    umask 077
    tmp="$(mktemp "$PAYRAM_INFO_DIR/.setup-key.XXXXXX")" || exit 1
    if printf '%s\n' "$1" > "$tmp" \
       && { [[ "$ORIGINAL_USER" == "root" ]] || chown "$ORIGINAL_USER:$(id -gn "$ORIGINAL_USER")" "$tmp"; } \
       && mv -f "$tmp" "$file"; then exit 0; fi
    rm -f "$tmp"
    exit 1
  ); then
    log "ERROR" "Could not save the setup key to $file"
    return 1
  fi
}

# Echo the saved setup key that PayRam accepts. Fails when none is saved. A key
# from --new-setup-key takes the old one's place here, once PayRam has its hash.
read_setup_key() {
  local name key hash wanted="${PAYRAM_SETUP_KEY_HASH:-}"
  # The container's own hash, not config.env's: --new-setup-key saves the new one
  # there first, and until the container is replaced PayRam knows only the old key.
  if payram_container_exists; then wanted="$(detect_container_env_value PAYRAM_SETUP_KEY_HASH)"; fi
  for name in "$SETUP_KEY_FILE_NAME" "$NEXT_SETUP_KEY_FILE_NAME"; do
    key="$(read_key_file "$PAYRAM_INFO_DIR/$name")"
    [[ -n "$key" ]] && hash="$(setup_key_hash "$key")" && [[ "$hash" == "$wanted" ]] || continue
    if [[ "$name" == "$NEXT_SETUP_KEY_FILE_NAME" ]]; then
      mv -f "$PAYRAM_INFO_DIR/$name" "$PAYRAM_INFO_DIR/$SETUP_KEY_FILE_NAME" || true
    fi
    printf '%s' "$key"
    return 0
  done
  return 1
}

# Echo the command that starts a PayRam that does not run. Without a container
# (a run was cut off while it replaced it), only --update makes one: of the same
# version, because without a container a newer one would come without a backup.
start_payram_command() {
  if payram_container_exists; then printf 'sudo docker start payram'; else build_remote_command sudo "--update --tag=$IMAGE_TAG"; fi
}

# Ask PayRam, from inside the container (see payram_answers), about its first
# account. Sets FIRST_ACCOUNT: exists, locked (sign-up needs the setup key),
# open (anyone can sign up) or unknown (no answer).
check_first_account() {
  local scheme schemes="http" body
  FIRST_ACCOUNT=unknown
  if [[ -n "${SSL_CERT_PATH:-}" ]]; then schemes="https http"; fi
  for scheme in $schemes; do
    body="$(docker exec payram wget -q -O - --no-check-certificate "$scheme://localhost/api/v1/member/root/exist" 2>/dev/null)" || continue
    case "$body" in
      *'"exist":true'*) FIRST_ACCOUNT=exists; return 0 ;;
      *'"exist":false'*)
        FIRST_ACCOUNT=open
        if [[ "$body" == *'"setupKeyRequired":true'* ]]; then FIRST_ACCOUNT=locked; fi
        return 0 ;;
    esac
  done
  return 0
}

# Set SIGNUP_ADDRESS to where a browser reaches PayRam, and SIGNUP_ADDRESS_NOTE
# to what the person has to put in it, if anything.
find_signup_address() {
  local token host ip="" port="" domain
  SIGNUP_ADDRESS_NOTE=""
  domain="$(get_current_ssl_domain)"
  if [[ -n "$domain" ]]; then
    SIGNUP_ADDRESS="https://$domain"
    return 0
  fi
  # The host port in front of PayRam's port 80; one bound to 127.0.0.1 has a
  # proxy in front of it.
  for token in ${RETAINED_PORTS:-}; do
    token="${token%/tcp}"
    host="${token%:*}"
    if [[ "${token##*:}" == 80 && "$host" != 127.* && "$host" != "[::1]"* ]]; then
      port="${host##*:}"
      break
    fi
  done
  if [[ -z "$port" ]]; then
    SIGNUP_ADDRESS="https://YOUR-PAYRAM-ADDRESS"
    SIGNUP_ADDRESS_NOTE="In place of $SIGNUP_ADDRESS, put the address you open PayRam with."
    return 0
  fi
  if [[ "$port" == 80 ]]; then port=""; else port=":$port"; fi
  if [[ "$OS_FAMILY" == "macos" ]]; then
    SIGNUP_ADDRESS="http://localhost$port"
    return 0
  fi
  # display_access_urls has already looked it up on a new install.
  if [[ -n "${ACCESS_PUBLIC_IP+x}" ]]; then ip="$ACCESS_PUBLIC_IP"; else ip="$(get_public_ip 2>/dev/null)" || ip=""; fi
  if [[ -z "$ip" ]]; then
    SIGNUP_ADDRESS="http://YOUR-SERVER-IP$port"
    SIGNUP_ADDRESS_NOTE="In place of YOUR-SERVER-IP, put this server's IP address (your hosting provider shows it)."
    return 0
  fi
  SIGNUP_ADDRESS="http://$ip$port"
  if [[ "${SSL_MODE:-}" == "external" ]]; then
    SIGNUP_ADDRESS_NOTE="Once your own HTTPS works, put https:// and your domain in place of $SIGNUP_ADDRESS."
  fi
}

# Output that goes to a file or another program can end up in a log.
output_is_a_terminal() { [[ -t 1 ]]; }

print_signup_link() {
  local key="$1"
  find_signup_address
  echo
  print_color "green" "🔑 Create your PayRam account with this link:"
  echo
  print_color "bold" "  $SIGNUP_ADDRESS/signup#setup=$key"
  echo
  if [[ -n "$SIGNUP_ADDRESS_NOTE" ]]; then print_color "yellow" "  $SIGNUP_ADDRESS_NOTE"; fi
  print_color "yellow" "  It holds your setup key, so only you can create the first account: keep it private. If you lose it, run this on the server:"
  print_color "gray" "  $(build_remote_command sudo --show-setup-key)"
  echo
}

# The end of an update, of a new install ("new-install"), and --show-setup-key
# ("asked"): the sign-up link while the first account does not exist, and no
# saved key once it does. After an update, an install without a setup key hears
# nothing; a new install that anyone could claim always says so. The key itself
# is shown only in a terminal or when asked. Never fails an install or update.
report_setup_key() {
  local asked="" new_install="" file="$PAYRAM_INFO_DIR/$SETUP_KEY_FILE_NAME" key=""
  local next_file="$PAYRAM_INFO_DIR/$NEXT_SETUP_KEY_FILE_NAME"
  case "${1:-}" in
    asked) asked=true ;;
    new-install) new_install=true ;;
  esac
  if [[ -z "$asked" ]]; then
    [[ -n "${PAYRAM_SETUP_KEY_HASH:-}" || -n "$new_install" ]] || return 0
    # A first start can still be setting up its database.
    if payram_container_running && ! payram_answers; then
      log "INFO" "Waiting for PayRam to answer (up to $SETUP_KEY_WAIT_MINUTES minutes)..."
      wait_until_payram_answers "$SETUP_KEY_WAIT_MINUTES" || true
    fi
  fi
  check_first_account

  if [[ "$FIRST_ACCOUNT" == exists ]]; then
    if [[ -e "$file" || -e "$next_file" ]]; then
      rm -f "$file" "$next_file"
      log "INFO" "This PayRam already has its first account, so the setup key is no longer needed and was deleted. Sign in with that account."
    elif [[ -n "$asked" ]]; then
      print_color "green" "✅ This PayRam already has its first account, so there is no sign-up link. Sign in with that account."
    fi
    return 0
  fi

  if [[ "$FIRST_ACCOUNT" == open ]]; then
    find_signup_address
    echo
    print_color "yellow" "⚠️  Nobody has created the first account yet, and anyone who opens the sign-up page can. Create yours now: $SIGNUP_ADDRESS/signup"
    if [[ -n "$SIGNUP_ADDRESS_NOTE" ]]; then print_color "yellow" "   $SIGNUP_ADDRESS_NOTE"; fi
    if [[ -n "$asked" ]] && image_may_check_setup_key; then
      print_color "gray" "   Or first make a link that only you have (PayRam restarts): $(build_remote_command sudo --new-setup-key)"
    fi
    return 0
  fi

  if [[ -n "$new_install" && -z "${PAYRAM_SETUP_KEY_HASH:-}" ]]; then
    find_signup_address
    echo
    print_color "yellow" "⚠️  PayRam does not answer yet (docker logs payram). Once it does, anyone who opens the sign-up page can create the first account. Create yours as soon as it runs: $SIGNUP_ADDRESS/signup"
    if [[ -n "$SIGNUP_ADDRESS_NOTE" ]]; then print_color "yellow" "   $SIGNUP_ADDRESS_NOTE"; fi
    return 0
  fi

  # No link while PayRam is stopped: how it is started decides which key it gets.
  if ! payram_container_running; then
    log "WARN" "PayRam is not running, so there is no sign-up link yet. Start it with: $(start_payram_command) - then get the link with: $(build_remote_command sudo --show-setup-key) - If it stops again, see why with: sudo docker logs payram"
    [[ -z "$asked" ]]; return
  fi

  key="$(read_setup_key)" || key=""
  if [[ "$FIRST_ACCOUNT" == unknown ]] && { [[ -z "$key" ]] || [[ -z "$(payram_image_version "payramapp/payram:$IMAGE_TAG")" ]] || ! image_may_check_setup_key; }; then
    log "WARN" "PayRam does not answer yet. Once it runs (docker logs payram), get your sign-up link with: $(build_remote_command sudo --show-setup-key)"
    [[ -z "$asked" ]]; return
  fi
  if [[ -z "$key" ]]; then
    find_signup_address
    echo
    print_color "yellow" "🔑 Nobody has created the first account yet. It needs the setup key, which is not saved on this server."
    print_color "gray" "   If you made the key yourself, open $SIGNUP_ADDRESS/signup#setup= with your key at the end."
    if [[ -n "$SIGNUP_ADDRESS_NOTE" ]]; then print_color "gray" "   $SIGNUP_ADDRESS_NOTE"; fi
    print_color "gray" "   If it is lost, make a new one: $(build_remote_command sudo --new-setup-key)"
    return 0
  fi
  if [[ -z "$asked" ]] && ! output_is_a_terminal; then
    echo
    print_color "green" "🔑 Your sign-up link is ready. It is secret, so it is not shown here, where it could end up in a log."
    print_color "yellow" "   To see it, run this on the server: $(build_remote_command sudo --show-setup-key)"
    return 0
  fi
  print_signup_link "$key"
  if [[ "$FIRST_ACCOUNT" == unknown ]]; then
    print_color "yellow" "  PayRam is still starting. Wait a few minutes before you open the link."
  fi
}

# --show-setup-key: the sign-up link again.
show_setup_key() {
  set_payram_directories
  if ! load_configuration; then
    log "ERROR" "PayRam is not installed for this user on this server. Run this as the user who installed it."
    return 1
  fi
  report_setup_key asked
}

# --new-setup-key: replace a lost key, or lock an open sign-up, while the first
# account does not exist. The container is recreated (its data stays), because
# PayRam reads the hash once, at its start.
new_setup_key() {
  local setup_key
  get_payram_directories || return 1
  if ! load_configuration; then
    log "ERROR" "PayRam is not installed for this user on this server. Run this as the user who installed it."
    return 1
  fi
  hold_updater_lock || return 1
  check_first_account
  case "$FIRST_ACCOUNT" in
    exists) report_setup_key asked; return 0 ;;
    unknown)
      log "ERROR" "PayRam does not answer, so this cannot tell whether the first account exists. Nothing was changed. Start PayRam ($(start_payram_command)), wait a few minutes and run this again."
      return 1 ;;
  esac
  # As the SSL wizard does: the ports, the version and the database connection
  # PayRam runs with now, checked before anything is stopped.
  build_publish_args
  sync_image_tag_from_container
  if ! image_may_check_setup_key; then
    log "ERROR" "PayRam $IMAGE_TAG has no setup key; that needs $SECURITY_RELEASE_VERSION or later. Nothing was changed. Create your account now, or update PayRam first."
    return 1
  fi
  check_database_tls_before_update || return 1
  check_database_with_new_image || return 1

  setup_key="$(new_random_setup_key)" || return 1
  PAYRAM_SETUP_KEY_HASH="$(setup_key_hash "$setup_key")" || return 1
  # This order must stay: a run can be cut off after any line. The old key is kept
  # until PayRam runs with the new one, and config.env gets a hash only after its key
  # is saved. The first line keeps a new key that PayRam already runs with.
  read_setup_key >/dev/null || true
  save_setup_key "$setup_key" "$NEXT_SETUP_KEY_FILE_NAME" || return 1
  save_configuration || return 1
  reconfigure_container || return 1
  # Docker could not stop or remove the old container: it still runs, with the old hash.
  if [[ "$(detect_container_env_value PAYRAM_SETUP_KEY_HASH)" != "$PAYRAM_SETUP_KEY_HASH" ]]; then
    log "ERROR" "Docker could not restart PayRam, so there is no new sign-up link yet. Run this again: $(build_remote_command sudo --new-setup-key)"
    return 1
  fi
  wait_until_payram_answers "$SETUP_KEY_WAIT_MINUTES" || true
  report_setup_key asked
}

# Pre-upgrade validation checklist
validate_upgrade_readiness() {
  log "INFO" "🔍 Performing pre-upgrade validation..."
  echo
  print_color "blue" "╔════════════════════════════════════════════════════════════╗"
  print_color "blue" "║                    🔍 UPGRADE READINESS CHECK              ║"
  print_color "blue" "╚════════════════════════════════════════════════════════════╝"
  echo
  
  local checks_passed=0
  local total_checks=7
  
  # Check 1: Configuration exists
  print_color "yellow" "📋 1/7 Checking existing configuration..."
  if [[ -f "$PAYRAM_INFO_DIR/config.env" ]]; then
    print_color "green" "   ✅ Configuration file found"
    ((checks_passed++))
  else
    print_color "red" "   ❌ Configuration file missing"
  fi
  
  # Check 2: Docker service
  print_color "yellow" "🐳 2/7 Checking Docker service..."
  if command -v docker >/dev/null 2>&1 && docker ps >/dev/null 2>&1; then
    print_color "green" "   ✅ Docker service is running"
    ((checks_passed++))
  else
    print_color "red" "   ❌ Docker service not available"
  fi
  
  # Check 3: Current container status
  print_color "yellow" "📦 3/7 Checking current PayRam container..."
  if docker ps --filter "name=^payram$" --format "{{.Names}}" | grep -q "payram"; then
    print_color "green" "   ✅ PayRam container is running"
    ((checks_passed++))
  else
    if docker ps -a --filter "name=^payram$" --format "{{.Names}}" | grep -q "payram"; then
      print_color "yellow" "   ⚠️  PayRam container exists but stopped"
      ((checks_passed++))
    else
      print_color "red" "   ❌ No PayRam container found"
    fi
  fi
  
  # Check 4: Disk space
  print_color "yellow" "💾 4/7 Checking disk space..."
  if check_disk_space_requirements_silent; then
    print_color "green" "   ✅ Sufficient disk space available"
    ((checks_passed++))
  else
    print_color "red" "   ❌ Insufficient disk space"
  fi
  
  # Check 5: Network connectivity
  print_color "yellow" "🌐 5/7 Checking network connectivity..."
  if curl -s --connect-timeout 5 --max-time 10 https://registry-1.docker.io >/dev/null 2>&1; then
    print_color "green" "   ✅ Docker registry accessible"
    ((checks_passed++))
  else
    print_color "red" "   ❌ Cannot reach Docker registry"
  fi
  
  # Check 6: Target image availability
  print_color "yellow" "🏷️  6/7 Checking target image availability..."
  local target_tag="${NEW_IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  if validate_docker_tag "$target_tag" >/dev/null 2>&1; then
    print_color "green" "   ✅ Target image 'payramapp/payram:$target_tag' is available"
    ((checks_passed++))
  else
    print_color "red" "   ❌ Target image 'payramapp/payram:$target_tag' not found"
  fi
  
  # Check 7: Database connectivity (if external)
  print_color "yellow" "🗄️  7/7 Checking database connectivity..."
  if ! database_is_bundled; then
    if tcp_check "$DB_HOST" "$DB_PORT" 5; then
      print_color "green" "   ✅ External database is reachable"
      ((checks_passed++))
    else
      print_color "red" "   ❌ Cannot reach external database"
    fi
  else
    print_color "green" "   ✅ Using internal database (no check needed)"
    ((checks_passed++))
  fi
  
  echo
  print_color "blue" "╔════════════════════════════════════════════════════════════╗"
  if [[ $checks_passed -eq $total_checks ]]; then
    print_color "green" "║  🎉 UPGRADE POSSIBLE: All checks passed ($checks_passed/$total_checks)          ║"
    print_color "blue" "║                                                            ║"
    print_color "green" "║  ✅ System is ready for upgrade                            ║"
    print_color "blue" "╚════════════════════════════════════════════════════════════╝"
    echo
    return 0
  elif [[ $checks_passed -ge 5 ]]; then
    print_color "yellow" "║  ⚠️  UPGRADE POSSIBLE: Some issues detected ($checks_passed/$total_checks)      ║"
    print_color "blue" "║                                                            ║"
    print_color "yellow" "║  🔧 Upgrade can proceed but with warnings                 ║"
    print_color "blue" "╚════════════════════════════════════════════════════════════╝"
    echo
    print_color "yellow" "⚠️  Some non-critical issues were found. Continue? (y/N): "
    if [[ "$UNATTENDED" == true ]]; then continue_choice=y; else read -r continue_choice; fi
    if [[ "$continue_choice" =~ ^[Yy]$ ]]; then
      return 0
    else
      log "INFO" "Upgrade cancelled by user"
      return 1
    fi
  else
    print_color "red" "║  ❌ UPGRADE NOT POSSIBLE: Critical issues found ($checks_passed/$total_checks)  ║"
    print_color "blue" "║                                                            ║"
    print_color "red" "║  🚫 Please resolve issues before upgrading                ║"
    print_color "blue" "╚════════════════════════════════════════════════════════════╝"
    echo
    print_color "red" "Please resolve the above issues before attempting upgrade."
    return 1
  fi
}

# --- BACKUP AND WAY BACK FOR A VERSION UPDATE ---
# One update, in this order: download the new image, stop PayRam, copy its data
# folder, set the old container aside (never delete it), start the new one, wait
# until it answers. Until it answers, every way out of the script (a failed step, a
# full disk, Ctrl-C, a lost SSH session) goes through undo_unfinished_update, which
# puts the version that ran before back with the data it had. Once PayRam answers
# on the new version the data is never put back: it may have sent payouts by then.
#
# The database is copied as files while it is stopped, not exported with pg_dump:
# a locked table or a large database cannot hold that up, and there is no time
# limit to run into.
PREVIOUS_CONTAINER="payram-previous"
PUTTING_BACK_MARKER=".putting-data-back"   # in PAYRAM_INFO_DIR while undo_unfinished_update moves the data
UPDATE_BACKUP_DIR=""        # this update's backup folder
UNFINISHED_UPDATE=""        # "" | stopped | replaced: what undo has to put back
DATABASE_BACKED_UP=false    # --database-backed-up
HEALTH_WAIT_MINUTES=10

# True when the backup is a copy of the stopped database's files. On macOS the
# database is in a Docker volume, so there is nothing to copy on the host.
database_files_on_host() {
  database_is_bundled && [[ "$OS_FAMILY" != "macos" && -f "$PAYRAM_CORE_DIR/db/postgres/PG_VERSION" ]]
}

# Kilobytes the backup needs: the data folder without its logs.
data_folder_kb() {
  local all logs
  all="$(du -skL "$PAYRAM_CORE_DIR" | cut -f1)"
  logs="$(du -skL "$PAYRAM_CORE_DIR/log" 2>/dev/null | cut -f1)"
  echo $(( all - ${logs:-0} ))
}

# Make the backup folder and check the copy fits, before anything is stopped.
prepare_update_backup() {
  local need_kb free_kb
  UPDATE_BACKUP_DIR="$PAYRAM_HOME/.payram-backups/$(date +%Y%m%d-%H%M%S)"
  (umask 077; mkdir -p "$UPDATE_BACKUP_DIR") || return 1
  cp -p "$PAYRAM_INFO_DIR/config.env" "$UPDATE_BACKUP_DIR/config.env" || return 1
  database_files_on_host || return 0

  need_kb="$(data_folder_kb)"
  free_kb="$(df -Pk "$UPDATE_BACKUP_DIR" | awk 'NR==2 {print $4}')"
  log "INFO" "Backup size: $(( need_kb / 1024 )) MB. Free space: $(( free_kb / 1024 )) MB."
  # 2 GB stay free for the new version to start in.
  if (( free_kb < need_kb + 2 * 1024 * 1024 )); then
    log "ERROR" "Not enough free space for a backup: $(( (need_kb + 2 * 1024 * 1024 - free_kb) / 1024 )) MB more is needed. Nothing was changed. Free that space, then run this again."
    rm -rf "$UPDATE_BACKUP_DIR"
    return 1
  fi
}

# Export an external database while PayRam keeps running.
export_external_database() {
  if [[ "$DATABASE_BACKED_UP" == true ]]; then
    log "INFO" "Using your own database backup (--database-backed-up)"
    return 0
  fi
  log "INFO" "Your database is hosted separately ($DB_HOST). Backing it up while PayRam keeps running; a large one takes a while..."
  # shellcheck disable=SC2016
  # The TLS settings payram-core uses: for require and the verify modes, the
  # data folder's CA certificate, else for verify-ca/verify-full the system's
  # CAs (the image's bundle file: libpq allows "system" with verify-full only).
  if (umask 077; docker exec payram sh -c 'ca="${PAYRAM_DATA_DIR:-/root/payram}/tls/db-ca.crt"; case "${POSTGRES_SSLMODE:-prefer}" in require|verify-*) if [ -z "${PGSSLROOTCERT:-}" ] && [ -f "$ca" ] && [ ! -L "$ca" ]; then export PGSSLROOTCERT="$ca"; elif [ -z "${PGSSLROOTCERT:-}" ]; then case "${POSTGRES_SSLMODE:-}" in verify-*) export PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt ;; esac; fi ;; esac; PGPASSWORD="$POSTGRES_PASSWORD" PGSSLMODE="${POSTGRES_SSLMODE:-prefer}" exec pg_dump -Fc --lock-wait-timeout=60s -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USERNAME" -d "$POSTGRES_DATABASE"' \
      > "$UPDATE_BACKUP_DIR/database.dump" 2> "$UPDATE_BACKUP_DIR/database.log"); then
    log "SUCCESS" "Database backup: $UPDATE_BACKUP_DIR/database.dump"
    return 0
  fi
  tail -n 3 "$UPDATE_BACKUP_DIR/database.log" | sed 's/^/   /'
  rm -rf "$UPDATE_BACKUP_DIR"
  log "ERROR" "Your database could not be backed up from here. Nothing was changed and PayRam keeps running. Make a backup or snapshot at your database host, then run:"
  print_color "gray" "  $(build_remote_command sudo --update --tag="$IMAGE_TAG" --yes --database-backed-up)"
  return 1
}

# Copy the stopped PayRam's data folder, without its logs. Links are followed (-L):
# a database kept on another disk through a link must be in the backup itself.
copy_data_folder() {
  local item
  mkdir -p "$UPDATE_BACKUP_DIR/data" || return 1
  for item in "$PAYRAM_CORE_DIR"/* "$PAYRAM_CORE_DIR"/.[!.]*; do
    [[ -e "$item" && "$item" != "$PAYRAM_CORE_DIR/log" ]] || continue
    cp -aL "$item" "$UPDATE_BACKUP_DIR/data/" || return 1
  done
}

disk_of() { df -Pk "$1" | awk 'NR==2 {print $1}'; }

# put_folder_back FOLDER: the backup's copy of it in the data folder again. What
# the failed version left is kept next to the backup.
put_folder_back() {
  local copy="$UPDATE_BACKUP_DIR/data/$1" folder="${PAYRAM_CORE_DIR:?}/${1:?}" left="$UPDATE_BACKUP_DIR/data-of-failed-version/$1"
  mkdir -p "$(dirname "$left")"
  if [[ -d "$folder" ]] && { mountpoint -q "$folder" 2>/dev/null || [[ "$(disk_of "$folder")" != "$(disk_of "$UPDATE_BACKUP_DIR")" ]]; }; then
    # On a disk of its own a folder cannot be moved, only emptied and filled. The
    # backup is whole; without room for what the failed version left, that goes.
    # ("/.": the folder can be a link to that disk.)
    if (( $(df -Pk "$UPDATE_BACKUP_DIR" | awk 'NR==2 {print $4}') > $(du -sk "$folder/." | cut -f1) + 1024 * 1024 )); then
      { mkdir -p "$left" && cp -a "$folder/." "$left/"; } || log "WARN" "What the failed version wrote could not be kept"
    fi
    find "$folder/" -mindepth 1 -delete && cp -a "$copy/." "$folder/"
  else
    # Moved, not copied: it needs no space and is done at once.
    mv "$folder" "$left" && mv "$copy" "$folder"
  fi   # no bare "return" above: in an EXIT trap it gives the status from before the trap
}

# Runs on every exit. Puts back the version that ran before an update that did
# not finish; does nothing otherwise.
undo_unfinished_update() {
  local stage="$UNFINISHED_UPDATE" folder
  [[ -n "$stage" ]] || return 0
  UNFINISHED_UPDATE=""
  set +e
  trap '' INT TERM HUP
  log "WARN" "The update did not finish. Going back to the version that ran before..."

  if [[ "$stage" == "stopped" ]]; then
    # Only a copy was being made: PayRam's own data was not touched.
    rm -rf "$UPDATE_BACKUP_DIR"
  else
    docker logs --tail 200 payram > "$UPDATE_BACKUP_DIR/failed-version.log" 2>&1
    if docker inspect "$PREVIOUS_CONTAINER" >/dev/null 2>&1; then
      docker stop -t 60 payram >/dev/null 2>&1
      # From here until the end the data is in two places: no later run may start on it.
      if ! echo "$UPDATE_BACKUP_DIR" > "$PAYRAM_INFO_DIR/$PUTTING_BACK_MARKER"; then
        log "ERROR" "The disk is full, so the data from before the update was not put back and PayRam was not started. Nothing is lost: it is in $UPDATE_BACKUP_DIR/data. Please contact PayRam support."
        return
      fi
      sync
      docker rm -f payram >/dev/null 2>&1
      for folder in db/postgres keys; do
        [[ -e "$UPDATE_BACKUP_DIR/data/$folder" ]] || continue
        if ! put_folder_back "$folder"; then
          log "ERROR" "The data from before the update could not be put back (is the disk full?), so PayRam was not started. Nothing is lost: it is in $UPDATE_BACKUP_DIR/data. Please contact PayRam support."
          return
        fi
      done
      sync; rm -f "$PAYRAM_INFO_DIR/$PUTTING_BACK_MARKER"
      docker rename "$PREVIOUS_CONTAINER" payram >/dev/null
    fi
    cp -p "$UPDATE_BACKUP_DIR/config.env" "$PAYRAM_INFO_DIR/config.env"
  fi

  wait_for_port_80
  docker start payram >/dev/null
  if wait_until_payram_answers "$HEALTH_WAIT_MINUTES"; then
    log "SUCCESS" "PayRam is running again on the version it had before, with its data. It was not updated."
  else
    log "ERROR" "PayRam did not start again. Its data is safe in $PAYRAM_CORE_DIR. See: docker logs payram"
  fi
  if [[ -f "$UPDATE_BACKUP_DIR/failed-version.log" ]]; then
    log "INFO" "What the new version reported: $UPDATE_BACKUP_DIR/failed-version.log (send this file to PayRam support)"
  fi
}

# A lost SSH session also takes the screen away: write to the log file from then on.
exit_on_lost_session() {
  exec >> "$LOG_FILE" 2>&1
  exit 129
}

# Keep this update's backup; remove the ones earlier updates made here.
remove_older_update_backups() {
  local dir
  for dir in "$PAYRAM_HOME/.payram-backups"/*/; do
    dir="${dir%/}"
    if [[ -f "$dir/config.env" && "$dir" != "$UPDATE_BACKUP_DIR" ]]; then rm -rf "$dir"; fi
  done
}

# --- DIGITALOCEAN DROPLETS FROM OLDER SNAPSHOTS ---
# The 1-Click image installs PayRam with this script. Older snapshots ran it
# their own way: payram.service started a container named payram-mainnet and
# deleted it on every stop, which payram-updater cannot work with. --update
# turns such a droplet into a normal install once, on the version it already
# runs, and then updates it like any other. If PayRam does not answer after the
# change, the droplet is put back as it was.
DROPLET_UNIT="/etc/systemd/system/payram.service"
DROPLET_CONTAINER="payram-mainnet"
DROPLET_DATA_DIR="/root/payram"
# The service file last: without it this is no longer an older droplet.
DROPLET_FILES=(/var/lib/cloud/scripts/per-instance/001-payram-first-boot.sh /opt/payram/welcome.sh /etc/update-motd.d/99-image-readme
  /usr/local/bin/payram-{logs,provision-secrets,status,use-external-db,wait-for-db} "$DROPLET_UNIT")
DROPLET_MARKER=".droplet-conversion"   # in PAYRAM_INFO_DIR from before the first change until the last
DROPLET_CONVERSION=""       # "running" while undo_droplet_conversion has something to put back

# A droplet someone moved by hand is a normal install, whatever is left of the
# old service file: it has a payram container or a config.env, and no marker.
is_older_droplet() {
  grep -qs -- "--name $DROPLET_CONTAINER" "$DROPLET_UNIT" || return 1
  if [[ -f "$PAYRAM_INFO_DIR/$DROPLET_MARKER" ]]; then return 0; fi
  if payram_container_exists; then return 1; fi
  payram_container_exists "$DROPLET_CONTAINER" || [[ ! -f "$PAYRAM_INFO_DIR/config.env" ]]
}

# True when the data folder, or a folder in it, is on a disk of its own.
droplet_data_is_mounted() {
  [[ -L "$DROPLET_DATA_DIR" ]] \
    || awk -v dir="$DROPLET_DATA_DIR" '$5 == dir || index($5, dir "/") == 1 { found = 1 } END { exit !found }' /proc/self/mountinfo
}

# Names of settings and folders the droplet's container has and a normal
# install does not carry over (someone edited payram.service or payram.env).
# Names only: a value can be a secret.
unknown_droplet_settings() {
  local image_id="$1" line
  local known=" AES_KEY BLOCKCHAIN_NETWORK_TYPE SERVER SSL_CERT_PATH POSTGRES_HOST POSTGRES_PORT POSTGRES_DATABASE POSTGRES_USERNAME POSTGRES_PASSWORD ${PASSTHROUGH_ENV_VARS[*]} "
  local from_image
  from_image="$(docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$image_id")"
  while IFS= read -r line; do
    [[ -n "${line#*=}" && "$known" != *" ${line%%=*} "* && "$line" != "PAYMENTS_APP_SERVER_URL=https://x.payram.com" ]] || continue
    grep -qxF -- "$line" <<< "$from_image" || echo "setting ${line%%=*}"
  done < <(docker inspect --type container "$DROPLET_CONTAINER" --format '{{range .Config.Env}}{{println .}}{{end}}')
  docker inspect --type container "$DROPLET_CONTAINER" --format '{{range .Mounts}}{{.Source}}:{{.Destination}}{{println}}{{end}}' \
    | grep -vxE "|$DROPLET_DATA_DIR:/root/payram|$DROPLET_DATA_DIR/log/supervisord:/var/log|$DROPLET_DATA_DIR/db/postgres:/var/lib/payram/db/postgres|/etc/letsencrypt:/etc/letsencrypt" \
    | sed 's/^/folder /' || true
}

# Write config.env from what the droplet's running container uses. The droplet
# keeps running as it was until this is done.
save_droplet_configuration() {
  local image_id unknown name
  if ! payram_container_exists "$DROPLET_CONTAINER"; then
    log "ERROR" "PayRam is not running on this droplet. Start it first: systemctl start payram"
    return 1
  fi
  # The same folder under both names: a run was cut off after moving it.
  if [[ -e "$PAYRAM_CORE_DIR" && ! "$PAYRAM_CORE_DIR" -ef "$DROPLET_DATA_DIR" ]] && ! rmdir "$PAYRAM_CORE_DIR" 2>/dev/null; then
    log "ERROR" "$PAYRAM_CORE_DIR already exists, so this droplet's data cannot take its place. Nothing was changed."
    return 1
  fi
  # Moving it would break the mount at the next restart, and an update's way back
  # needs the data and its backup on one disk.
  if [[ ! -e "$PAYRAM_CORE_DIR" ]] && droplet_data_is_mounted; then
    log "ERROR" "$DROPLET_DATA_DIR is on a disk of its own, which this change does not support. Nothing was changed; please contact PayRam support."
    return 1
  fi
  image_id="$(docker inspect --type container --format '{{.Image}}' "$DROPLET_CONTAINER")"
  unknown="$(unknown_droplet_settings "$image_id")"
  if [[ -n "$unknown" ]]; then
    log "ERROR" "This droplet's PayRam was given extra settings that would be lost, so nothing was changed. Remove them from $DROPLET_UNIT or /etc/payram/payram.env if you do not need them, or ask PayRam support:"
    printf '%s\n' "$unknown" | sed 's/^/   /'
    return 1
  fi

  NETWORK_TYPE="$(detect_container_env_value BLOCKCHAIN_NETWORK_TYPE "$DROPLET_CONTAINER")"
  SERVER="$(detect_container_env_value SERVER "$DROPLET_CONTAINER")"
  SSL_CERT_PATH="$(detect_container_env_value SSL_CERT_PATH "$DROPLET_CONTAINER")"
  DB_HOST="$(detect_container_env_value POSTGRES_HOST "$DROPLET_CONTAINER")"
  DB_PORT="$(detect_container_env_value POSTGRES_PORT "$DROPLET_CONTAINER")"
  DB_NAME="$(detect_container_env_value POSTGRES_DATABASE "$DROPLET_CONTAINER")"
  DB_USER="$(detect_container_env_value POSTGRES_USERNAME "$DROPLET_CONTAINER")"
  # Without one, the bundled database: the value every install passes for it.
  DB_PASSWORD="$(detect_container_env_value POSTGRES_PASSWORD "$DROPLET_CONTAINER")"
  DB_PASSWORD="${DB_PASSWORD:-payram123}"
  for name in "${PASSTHROUGH_ENV_VARS[@]}"; do
    printf -v "$name" '%s' "$(detect_container_env_value "$name" "$DROPLET_CONTAINER")"
  done
  if database_is_bundled && [[ ! -f "$DROPLET_DATA_DIR/db/postgres/PG_VERSION" ]]; then
    log "ERROR" "PayRam's database is not in $DROPLET_DATA_DIR. Nothing was changed; please contact PayRam support."
    return 1
  fi
  AES_KEY="$(read_key_file "$DROPLET_DATA_DIR/keys/$INSTALL_KEY_FILE_NAME")"
  AES_KEY="${AES_KEY:-$(detect_container_env_value AES_KEY "$DROPLET_CONTAINER")}"
  if [[ -z "$AES_KEY" ]]; then
    log "ERROR" "The install key was not found on this droplet. Nothing was changed; please contact PayRam support."
    return 1
  fi
  RETAINED_PORTS="$(detect_container_published_ports "$DROPLET_CONTAINER" | tr '\n' ' ')"
  if [[ -z "$RETAINED_PORTS" ]]; then
    log "ERROR" "This droplet's PayRam publishes no port, so $DROPLET_UNIT was changed in a way a normal install does not support. Nothing was changed; please contact PayRam support."
    return 1
  fi

  # "latest" moves with every download; the version it holds now does not.
  IMAGE_TAG="$(payram_image_version "$image_id")"
  if [[ -z "$IMAGE_TAG" ]]; then
    log "ERROR" "Cannot tell which PayRam version this droplet runs. Nothing was changed; please contact PayRam support."
    return 1
  fi
  docker tag "$image_id" "payramapp/payram:$IMAGE_TAG" || return 1
  mkdir -p "$PAYRAM_INFO_DIR" && touch "$PAYRAM_INFO_DIR/$DROPLET_MARKER" && save_configuration && sync
}

# Runs on every exit. Puts the droplet back when its conversion did not finish.
undo_droplet_conversion() {
  local report
  [[ "$DROPLET_CONVERSION" == running ]] || return 0
  DROPLET_CONVERSION=""
  set +e
  trap '' INT TERM HUP
  log "WARN" "The change did not finish. Putting this droplet back as it was..."
  report="$PAYRAM_HOME/payram-droplet-report.log"
  (umask 077; docker logs --tail 200 payram > "$report" 2>&1)
  docker rm -f payram >/dev/null 2>&1
  # The service starts "latest": make that the version that ran, also when a
  # newer one was downloaded meanwhile.
  docker tag "payramapp/payram:$IMAGE_TAG" payramapp/payram:latest
  # The folder goes back only to where nothing is: never into another one.
  if [[ "$(readlink "$DROPLET_DATA_DIR")" == "$PAYRAM_CORE_DIR" ]]; then rm -f "$DROPLET_DATA_DIR"; fi
  if [[ -e "$PAYRAM_CORE_DIR" && ! -e "$DROPLET_DATA_DIR" ]]; then
    mv "$PAYRAM_CORE_DIR" "$DROPLET_DATA_DIR"
  fi
  rm -f "$PAYRAM_INFO_DIR/config.env" "$PAYRAM_INFO_DIR/$DROPLET_MARKER"
  systemctl enable --now "$(basename "$DROPLET_UNIT")" >/dev/null 2>&1
  if wait_until_payram_answers "$HEALTH_WAIT_MINUTES" "$DROPLET_CONTAINER"; then
    log "SUCCESS" "PayRam runs on this droplet as it did before. It was not updated. Details for PayRam support: $LOG_FILE and $report"
  else
    log "ERROR" "PayRam did not start again. Its data is safe in $DROPLET_DATA_DIR. See: journalctl -u payram"
  fi
}

# Every step checks itself: the callers use `|| return`, which turns set -e off.
move_droplet_to_standard_layout() {
  local unit
  unit="$(basename "$DROPLET_UNIT")"
  systemctl disable "$unit" >/dev/null 2>&1 || return 1
  # Stopped here first: the unit gives the database only ten seconds.
  docker stop -t 120 "$DROPLET_CONTAINER" >/dev/null 2>&1
  systemctl stop "$unit" || return 1
  docker rm -f "$DROPLET_CONTAINER" >/dev/null 2>&1
  docker stop -t 120 payram >/dev/null 2>&1   # half made by a run that was cut off
  docker rm payram >/dev/null 2>&1

  if [[ ! -e "$PAYRAM_CORE_DIR" ]]; then
    mv "$DROPLET_DATA_DIR" "$PAYRAM_CORE_DIR" || return 1
  fi
  # The old path keeps working, for backup jobs that use it.
  [[ -e "$DROPLET_DATA_DIR" ]] || ln -s "$PAYRAM_CORE_DIR" "$DROPLET_DATA_DIR" || return 1
  if database_is_bundled && ! database_files_on_host; then
    log "ERROR" "PayRam's database is not in $PAYRAM_CORE_DIR, so it would start empty"
    return 1
  fi

  build_publish_args
  run_payram_container || return 1
  if ! wait_until_payram_answers "$HEALTH_WAIT_MINUTES"; then
    log "ERROR" "PayRam did not answer after the change"
    return 1
  fi
}

convert_older_droplet() {
  local file kept="$PAYRAM_HOME/.payram-backups/droplet-setup"
  if [[ "$PAYRAM_HOME" != /root ]]; then
    log "ERROR" "On a DigitalOcean droplet PayRam belongs to root. Log in as root and run this again."
    return 1
  fi
  log "INFO" "This is a DigitalOcean droplet from an older snapshot. It becomes a normal PayRam install first: same version, same data, and PayRam is away for a moment."
  if [[ -f "$PAYRAM_INFO_DIR/config.env" && ! -f "$PAYRAM_INFO_DIR/$DROPLET_MARKER" ]]; then
    log "ERROR" "$PAYRAM_INFO_DIR/config.env exists, but not from this step, so it may not match this droplet. Nothing was changed. Move it away and run this again."
    return 1
  fi
  # The service is off only when an earlier run was cut off (power loss) after it
  # saved the settings: go on from them. Otherwise read what runs now.
  if [[ ! -f "$PAYRAM_INFO_DIR/config.env" ]] || payram_container_exists "$DROPLET_CONTAINER" \
     || systemctl is-enabled --quiet "$(basename "$DROPLET_UNIT")"; then
    detect_system_info
    save_droplet_configuration || return 1
  fi
  load_configuration || return 1

  if ! payram_answers; then
    trap undo_droplet_conversion EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap exit_on_lost_session HUP
    DROPLET_CONVERSION=running
    move_droplet_to_standard_layout || return 1
    DROPLET_CONVERSION=""
    trap - EXIT INT TERM HUP
  fi
  # On the disk, and the same key, before the other copies of it go.
  sync
  if [[ "$(read_key_file "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME")" != "$AES_KEY" ]]; then
    log "ERROR" "The install key was not saved in $PAYRAM_CORE_DIR/keys. PayRam runs; please contact PayRam support before you update it."
    return 1
  fi
  save_configuration || return 1

  if command -v ufw >/dev/null 2>&1; then
    # The updater listens on Docker's bridge, which the droplet's firewall blocks.
    ufw allow in on docker0 to any port 2567 proto tcp >/dev/null || true
    if database_is_bundled; then ufw delete allow 5432/tcp >/dev/null 2>&1 || true; fi
  fi
  # The old setup is kept, private, but no longer runs.
  (umask 077; mkdir -p "$kept")
  for file in "${DROPLET_FILES[@]}"; do
    if [[ -e "$file" ]]; then mv -f "$file" "$kept/"; fi
  done
  # Its settings files are not: they hold the install key and the database
  # password, which are in the keys folder and config.env now. After the service,
  # which would start on an empty database without them.
  for file in "$PAYRAM_CORE_DIR/payram.env" /etc/payram/payram.env; do
    if [[ -f "$file" ]]; then shred_file "$file"; fi
  done
  rm -f "$PAYRAM_INFO_DIR/$DROPLET_MARKER"
  systemctl daemon-reload
  log "SUCCESS" "This droplet is a normal PayRam install now"
  log "WARN" "If you have your own backup job, certificate renewal or scripts, change them: the data is in $PAYRAM_CORE_DIR (was $DROPLET_DATA_DIR) and the container is called payram (was $DROPLET_CONTAINER)"
}

# Container update workflow
update_payram_container() {
  log "INFO" "Starting PayRam update process..."
  
  # Load existing configuration
  get_payram_directories
  if is_older_droplet; then
    convert_older_droplet || return 1
  fi
  hold_updater_lock || return 1
  if ! load_configuration; then
    log "ERROR" "Cannot update - no existing configuration found"
    log "INFO" "Please run initial setup first (without --update flag)"
    return 1
  fi
  
  check_bundled_database_sslmode || return 1
  check_database_tls_before_update || return 1

  # Validate upgrade readiness
  if ! validate_upgrade_readiness; then
    log "ERROR" "Upgrade validation failed"
    return 1
  fi

  # Read the ports the existing container publishes now, before anything is
  # stopped or removed: the recreate below uses them, and so does every save
  # of config.env from here on.
  build_publish_args

  # "Current" is the version the container runs, not the one config.env
  # last recorded (dashboard updates never write config.env).
  sync_image_tag_from_container
  remember_previous_image_version

  local current_tag="$IMAGE_TAG"
  local target_tag="${NEW_IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  
  log "INFO" "Update Configuration:"
  log "INFO" "  Current version: $current_tag"
  log "INFO" "  Target version: $target_tag"
  
  # Version selection menu
  print_color "blue" "Update Options:"
  print_color "yellow" "1) Update to target version: $target_tag"
  print_color "yellow" "2) Keep current version: $current_tag"
  print_color "yellow" "3) Cancel update"
  
  while true; do
    if [[ "$ASSUME_YES" == true ]]; then
      choice=1
    else
      read -e -p "Select option (1-3): " choice
    fi
    case $choice in
      1)
        IMAGE_TAG="$target_tag"
        break
        ;;
      2)
        IMAGE_TAG="$current_tag"
        log "INFO" "Keeping current version"
        break
        ;;
      3)
        log "INFO" "Update cancelled by user"
        return 0
        ;;
      *)
        print_color "red" "Invalid option. Please select 1-3."
        ;;
    esac
  done
  
  carry_api_listen_for_published_api

  # Show final configuration
  log "INFO" "Final Update Configuration:"
  log "INFO" "  Image: payramapp/payram:$IMAGE_TAG"
  log "INFO" "  Network: $NETWORK_TYPE"
  log "INFO" "  Server: $SERVER"
  log "INFO" "  Database: $DB_HOST:$DB_PORT/$DB_NAME"
  database_is_bundled || log "INFO" "  Database TLS: ${POSTGRES_SSLMODE:-prefer}$(! sslmode_allows_plaintext "${POSTGRES_SSLMODE:-}" && [[ -f "$(database_ca_file)" ]] && printf ' (CA certificate %s)' "$(database_ca_file)")"
  warn_database_tls
  warn_waiting_payouts_end_at_update "$(running_payram_version)"
  
  if [[ "$ASSUME_YES" != true ]]; then
    read -e -p "Press [Enter] to proceed with update..."
  fi

  # Same tag: nothing to download. A restart keeps every published port, so
  # it is enough unless the container still publishes the database port;
  # that container is recreated from the local image without it. With no
  # container at all (an earlier update stopped part-way), the container is
  # started from the local image.
  local is_same_version=false
  if [[ "$IMAGE_TAG" == "$current_tag" ]]; then
    is_same_version=true
    if payram_container_exists && ! publishes_database_port && ! passthrough_env_differs_from_container; then
      log "INFO" "Same version selected — restarting container without re-pulling..."
      restart_payram_container || return 1
      log "SUCCESS" "PayRam restarted on $IMAGE_TAG"
      repair_certificate_renewal
      install_updater_or_warn
      return 0
    fi
    if payram_container_exists && publishes_database_port; then
      log "INFO" "Same version selected, but the container still publishes the database port — recreating it from the local image without that port..."
    elif payram_container_exists; then
      log "INFO" "Same version selected, but an optional container setting changed — recreating the container from the local image with it..."
    else
      log "INFO" "Same version selected, but there is no PayRam container (an earlier update may have stopped part-way) — starting $IMAGE_TAG..."
    fi
  fi

  deploy_payram_container_update "$is_same_version"
}

# Replace the payram container with one running payramapp/payram:$IMAGE_TAG.
# IS_SAME_VERSION is "true" when the tag does not change. Uses PUBLISH_ARGS,
# which update_payram_container builds while the old container still
# exists. The image is made ready BEFORE the old container is touched, so a
# failed download leaves PayRam as it was: a same-version recreate uses the
# local image and downloads it only when it is missing; a version change
# always downloads. Old images are removed only after the new container runs.
# connect_with_new_image: does PayRam in the image about to run reach its
# external database? It asks PayRam's own database client, as PayRam's own user:
# psql accepts certificates PayRam refuses (a name only in the CN), and root
# reads a CA file PayRam cannot. Prints PayRam's reason when it does not.
connect_with_new_image() {
  local image="payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}" name env_args=()
  mkdir -p "$PAYRAM_CORE_DIR/log"   # the --tmpfs below needs it: the data folder is read-only there
  for name in POSTGRES_SSLMODE PGSSLROOTCERT; do
    if [[ -n "${!name:-}" ]]; then env_args+=(-e "$name"); fi
  done
  (
    export POSTGRES_PASSWORD="$DB_PASSWORD" POSTGRES_SSLMODE PGSSLROOTCERT
    docker run --rm --name payram-database-check --user payram --entrypoint /payram \
      ${env_args[@]+"${env_args[@]}"} -e POSTGRES_PASSWORD \
      -e POSTGRES_HOST="$DB_HOST" -e POSTGRES_PORT="$DB_PORT" \
      -e POSTGRES_DATABASE="$DB_NAME" -e POSTGRES_USERNAME="$DB_USER" \
      -v "$PAYRAM_CORE_DIR":/root/payram:ro --tmpfs /root/payram/log:mode=1777 \
      "$image" check-database 2>&1 >/dev/null
  ) | awk '/^check-database: / { on = 1; sub(/^check-database: /, "") } on { gsub(/[[:space:]]+/, " "); sub(/^ /, ""); printf "%s%s", sep, $0; sep = " " }' | cut -c1-600
  return "${PIPESTATUS[0]}"
}

# check_database_with_new_image [new-install]: called once the new image is here
# and before anything is stopped or removed. An external database has no copy to
# go back to.
check_database_with_new_image() {
  local version reason name running=""
  if database_is_bundled; then return 0; fi
  # config.env can hold another login than PayRam runs with: changed by hand, or
  # a password with a $ that an older version of this script saved unquoted.
  for name in HOST PORT DATABASE USERNAME PASSWORD; do running+="$(detect_container_env_value "POSTGRES_$name")|"; done
  if payram_container_running && [[ -n "$(detect_container_env_value POSTGRES_PASSWORD)" && "$running" != "$DB_HOST|${DB_PORT:-5432}|$DB_NAME|$DB_USER|$DB_PASSWORD|" ]] \
     && ! database_probe "${POSTGRES_SSLMODE:-prefer}"; then
    log "ERROR" "PayRam runs with another database login than the one saved in $PAYRAM_INFO_DIR/config.env, and the saved one does not work. Nothing was changed: PayRam keeps running. Correct the DB_ lines in that file (the password in single quotes), then run this again."
    return 1
  fi
  version="$(payram_image_version "payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}")"
  if [[ -z "$version" ]]; then return 0; fi
  # A container made by hand can have its CA file in a folder of its own, which
  # the new container does not get.
  case "${PGSSLROOTCERT:-}" in
    ""|system|/etc/ssl/*) ;;
    *)
      if [[ "$PGSSLROOTCERT" != /root/payram/* || ! -f "$PAYRAM_CORE_DIR/${PGSSLROOTCERT#/root/payram/}" ]]; then
        log "ERROR" "PayRam's container uses the CA certificate $PGSSLROOTCERT, which the new one would not have. Nothing was changed. Copy it to $PAYRAM_CORE_DIR/tls/, add the line PGSSLROOTCERT=/root/payram/tls/<file name> to $PAYRAM_INFO_DIR/config.env, and run this again."
        return 1
      fi ;;
  esac
  if version_is_below "$version" "$DATABASE_CHECK_VERSION"; then
    # Older versions have no such command and do not read tls/db-ca.crt: what
    # psql verified with that file, PayRam would refuse. Fine when it does not need it.
    if [[ "${POSTGRES_SSLMODE:-}" == verify-* && -z "${PGSSLROOTCERT:-}" && -e "$(database_ca_file)" ]] \
       && ! database_probe "$POSTGRES_SSLMODE" without-ca; then
      if [[ "${1:-}" == new-install && -z "${INVOKED_POSTGRES_SSLMODE:-}" ]]; then
        POSTGRES_SSLMODE=require
        log "WARN" "PayRam $version connects encrypted to your database (require) but does not check its certificate with $(database_ca_file) yet. Once you run PayRam $DATABASE_CHECK_VERSION or later, turn that on with: sudo env POSTGRES_SSLMODE=verify-full bash -c 'bash <(curl -fsSL $PAYRAM_REMOTE_URL) --update'"
        return 0
      fi
      log "ERROR" "PayRam $version does not use the CA certificate $(database_ca_file); that needs PayRam $DATABASE_CHECK_VERSION or later. Install a later version, or run this again with POSTGRES_SSLMODE=require (encrypted, without checking the certificate)."
      return 1
    fi
    return 0
  fi
  log "INFO" "Checking that PayRam $version reaches your database..."
  if reason="$(connect_with_new_image)"; then return 0; fi
  if [[ "${1:-}" == new-install && -z "${INVOKED_POSTGRES_SSLMODE:-}" && "$POSTGRES_SSLMODE" == verify-full ]]; then
    # The installer chose verify-full with psql, which is less strict about names.
    POSTGRES_SSLMODE=verify-ca
    if connect_with_new_image >/dev/null; then
      log "WARN" "The database's certificate is signed by your CA, but does not name $DB_HOST the way PayRam needs it (${reason:-no reason given}). PayRam connects encrypted and checks the certificate, not the name (verify-ca)."
      return 0
    fi
    POSTGRES_SSLMODE=verify-full
  fi
  log "ERROR" "PayRam $version cannot connect to your database: ${reason:-no reason given}"
  if payram_container_exists; then
    log "ERROR" "Nothing was changed: PayRam keeps running as it was."
  fi
  return 1
}

# An earlier way back stopped half way (power loss, full disk): the database or
# the key may be missing here, and a start would make new ones.
refuse_half_restored_data() {
  [[ -f "$PAYRAM_INFO_DIR/$PUTTING_BACK_MARKER" ]] || return 0
  log "ERROR" "An earlier update stopped while it was putting PayRam's data back. Nothing is lost: the data is in $(cat "$PAYRAM_INFO_DIR/$PUTTING_BACK_MARKER"). Nothing was changed; please contact PayRam support."
  return 1
}

deploy_payram_container_update() {
  local is_same_version="${1:-false}"
  local image="payramapp/payram:${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  local running_version="" running_ref="" prepared=false target_version
  show_progress 10 10 "Deploying updated PayRam container..."

  # What runs now, read before the download below can move a tag such as latest.
  if payram_container_running; then
    running_version="$(running_payram_version)"
    running_ref="$(detect_container_image)"
  fi

  refuse_half_restored_data || return 1

  # The data was encrypted with the key PayRam runs with: never make a new one here.
  AES_KEY="${AES_KEY:-$(read_key_file "$PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME")}"
  AES_KEY="${AES_KEY:-$(detect_container_env_value AES_KEY)}"
  if [[ -z "$AES_KEY" ]]; then
    log "ERROR" "PayRam's install key was not found in $PAYRAM_CORE_DIR/keys, $PAYRAM_INFO_DIR or the PayRam container. Nothing was changed. Put your backup of it in $PAYRAM_CORE_DIR/keys/$INSTALL_KEY_FILE_NAME, then run this again."
    return 1
  fi
  # An install made before v3.14 keeps its key in config.env or in
  # ~/.payraminfo/aes/: save it to keys/install.key now, before anything is
  # stopped. The old file stays where it is.
  persist_install_key || return 1

  if [[ "$is_same_version" == true ]] && docker image inspect "$image" >/dev/null 2>&1; then
    log "INFO" "Using the local image $image (nothing to download)"
  elif ! validate_docker_tag "${IMAGE_TAG:-$DEFAULT_IMAGE_TAG}" || ! pull_payram_image; then
    if payram_container_exists; then
      log "ERROR" "Update stopped before anything was changed: the existing PayRam container is untouched"
    else
      log "ERROR" "PayRam is not running: there is no PayRam container and $image could not be downloaded. Run the update again once the download works."
    fi
    return 1
  fi

  carry_api_listen_for_published_api
  check_database_with_new_image || return 1

  # Going below v3.14: prepare the data for the older version before anything is
  # stopped. Only a running v3.14+ container to a target KNOWN to be older.
  target_version="$(payram_image_version "$image")"
  if [[ -n "$target_version" ]] && version_predates_security_release "$target_version"; then
    if [[ -n "$running_version" ]] && ! version_predates_security_release "$running_version"; then
      prepare_rollback_in_container "$running_version" "$running_ref" || return 1
      prepared=true
    elif install_key_persisted_by_core && payram_container_exists && ! payram_container_running; then
      log "WARN" "PayRam is not running, so prepare-rollback cannot run. If it last ran v3.14 or newer, ${IMAGE_TAG:-$DEFAULT_IMAGE_TAG} cannot read its data: start the newer version, run 'docker exec payram /payram prepare-rollback', then update again."
    fi
  fi

  # A new version gets a backup first. Going back to a version before v3.14
  # ("prepared") does not: its old container is locked and cannot be put back.
  local has_backup=false has_way_back=false
  if [[ "$is_same_version" != true && "$prepared" != true ]] && payram_container_exists; then
    if database_is_bundled && [[ "$OS_FAMILY" != "macos" ]] && ! database_files_on_host; then
      log "ERROR" "PayRam's database is not in $PAYRAM_CORE_DIR, so the new version would start empty. Nothing was changed. Run this as the user who installed PayRam."
      return 1
    fi
    if ! database_is_bundled && [[ "$DATABASE_BACKED_UP" != true ]] && ! payram_container_running; then
      log "ERROR" "PayRam is not running, so it cannot back up your database. Nothing was changed. Start it (docker start payram) and run this again; or make a backup or snapshot at your database host, then run:"
      print_color "gray" "  $(build_remote_command sudo --update --tag="$IMAGE_TAG" --yes --database-backed-up)"
      return 1
    fi
    prepare_update_backup || return 1
    has_backup=true
    if database_files_on_host; then
      has_way_back=true
      trap undo_unfinished_update EXIT
      trap 'exit 130' INT
      trap 'exit 143' TERM
      trap exit_on_lost_session HUP
    elif ! database_is_bundled; then
      export_external_database || return 1
    else
      log "WARN" "The database is in a Docker volume on macOS, so it is not part of the backup"
    fi
  fi

  if [[ "$has_way_back" == true ]]; then
    log "INFO" "Stopping PayRam to copy its data. PayRam is offline until the new version runs; please leave this open..."
    UNFINISHED_UPDATE=stopped
    stop_payram 120
    if ! copy_data_folder; then
      log "ERROR" "PayRam's data could not be copied"
      return 1
    fi
    log "SUCCESS" "Backup: $UPDATE_BACKUP_DIR (keep it private: it holds your keys)"
    if docker inspect "$PREVIOUS_CONTAINER" >/dev/null 2>&1; then
      docker rm -f "$PREVIOUS_CONTAINER" >/dev/null   # left by an update that lost power
    fi
    UNFINISHED_UPDATE=replaced
    docker rename payram "$PREVIOUS_CONTAINER"
  elif payram_container_exists; then
    log "INFO" "Stopping existing PayRam container..."
    stop_payram 60 2>/dev/null || true
    log "INFO" "Removing the old PayRam container..."
    if ! docker rm -v payram >/dev/null 2>&1; then
      if [[ "$prepared" == true ]]; then
        # Prepared and stopped: `docker start` would be refused. Replace it.
        log "ERROR" "Could not remove the old PayRam container, and it is prepared for the older version, so it will not start again. Remove it with: docker rm -f payram  - then run this script again with --tag=$target_version to finish going back, or with --tag=$(payram_image_tag "$running_ref") to put the newer version back (a new container does not carry the rollback lock)."
      else
        log "ERROR" "Could not remove the old PayRam container; starting it again unchanged"
        docker start payram >/dev/null 2>&1 || true
      fi
      return 1
    fi
  fi

  # Save configuration BEFORE starting container (update-specific fix)
  save_configuration

  log "INFO" "Starting updated PayRam container..."
  # Without a way back, the running check below reports a container that did not start.
  if ! run_payram_container && [[ "$has_way_back" == true ]]; then
    log "ERROR" "PayRam $IMAGE_TAG could not be started"
    return 1
  fi

  # With a way back, the new version stays only if it answers.
  if [[ "$has_way_back" == true ]]; then
    log "INFO" "Waiting for PayRam $IMAGE_TAG to answer (up to $HEALTH_WAIT_MINUTES minutes)..."
    if ! wait_until_payram_answers "$HEALTH_WAIT_MINUTES"; then
      log "ERROR" "PayRam $IMAGE_TAG did not start"
      return 1
    fi
    UNFINISHED_UPDATE=""
    trap - EXIT INT TERM HUP
    docker rm "$PREVIOUS_CONTAINER" >/dev/null 2>&1 || true
  fi

  # Verify deployment
  sleep 5
  if docker ps --filter name=payram --filter status=running --format '{{.Names}}' | grep -wq '^payram$'; then
    log "SUCCESS" "PayRam container updated successfully!"

    # Perform health check
    if perform_health_check; then
      log "SUCCESS" "PayRam application is healthy and ready!"
      if [[ "$has_backup" == true ]]; then remove_older_update_backups; fi
    else
      log "WARN" "Container started but health check failed - may need time to initialize"
    fi

    offer_old_key_file_removal

    if [[ "$is_same_version" != true ]]; then
      log "INFO" "Cleaning up old PayRam images..."
      remove_payram_images "$image"
    fi

    repair_certificate_renewal

    # Install/update the updater service for existing deployments
    install_updater_or_warn

    return 0
  else
    log "ERROR" "PayRam container failed to start"
    log "INFO" "Check logs with: docker logs payram"
    if [[ "$prepared" == true ]]; then
      log "INFO" "The data is prepared for the older version. To run the newer version again, use: --update --tag=$(payram_image_tag "$running_ref") (the new container does not carry the rollback lock)."
    fi
    return 1
  fi
}

# Recreate PayRam container with updated env — data is NEVER deleted (no docker rm -v)
reconfigure_container() {
  log "INFO" "Recreating PayRam container with updated configuration..."
  refuse_half_restored_data || return 1
  hold_updater_lock || return 1

  # Save the install key to keys/install.key before anything is stopped.
  persist_install_key || return 1

  # Retain the existing container's published ports across the recreate
  # (must run before the docker rm below).
  build_publish_args
  # An install made without a certificate publishes port 80 only, and with one
  # PayRam answers on 443.
  if [[ -n "${SSL_CERT_PATH:-}" && " $RETAINED_PORTS " != *:443[\ /]* ]]; then
    if is_port_free 443; then
      RETAINED_PORTS="${RETAINED_PORTS:+$RETAINED_PORTS }443:443"
      build_publish_args
      save_configuration || return 1
    else
      log "WARN" "Port 443 is in use by another service, so PayRam's HTTPS is not reachable from outside"
    fi
  fi

  print_color "yellow" "⏹️  Stopping PayRam container..."
  stop_payram 60 2>/dev/null || true
  print_color "green" "   ✅ Stopped"

  print_color "yellow" "🗑️  Removing container (volumes and data preserved)..."
  docker rm payram 2>/dev/null || true
  print_color "green" "   ✅ Removed"

  print_color "yellow" "🚀 Starting PayRam with updated configuration..."
  # The running check below reports a container that did not start.
  run_payram_container || true

  sleep 5
  if docker ps --filter name=payram --filter status=running --format '{{.Names}}' | grep -wq '^payram$'; then
    print_color "green" "   ✅ Container started"
    return 0
  else
    log "ERROR" "Container failed to start after reconfiguration"
    print_color "red" "   ❌ Failed — check: docker logs payram"
    return 1
  fi
}

# --- SSL UPDATE WIZARD ---

configure_ssl_update_letsencrypt() {
  local current_domain
  current_domain=$(get_current_ssl_domain)

  echo
  print_color "bold" "🔒 Let's Encrypt SSL"
  echo

  # Domain input — default to current domain if one exists
  local new_domain
  if [[ -n "$current_domain" ]]; then
    read -e -p "Enter domain name [$current_domain]: " new_domain
    new_domain="${new_domain:-$current_domain}"
  else
    while true; do
      read -e -p "Enter domain name (e.g. pay.example.com): " new_domain
      [[ -n "$new_domain" ]] && break
      print_color "red" "Domain cannot be empty"
    done
  fi

  if [[ ! "$new_domain" =~ ^[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?)*$ ]]; then
    print_color "red" "❌ Invalid domain format"
    return 1
  fi

  local new_cert_path="/etc/letsencrypt/live/$new_domain"

  # Your own certificate is where Let's Encrypt's goes. PayRam cannot start
  # without the one it uses, so that is not moved while PayRam uses it.
  local own_certificate=""
  if [[ -d "$new_cert_path" && ! -f "/etc/letsencrypt/renewal/$new_domain.conf" ]]; then
    if [[ "${SSL_CERT_PATH%/}" == "$new_cert_path" ]]; then
      print_color "yellow" "PayRam uses your own certificate for $new_domain. Choose 'Remove SSL' first, then Let's Encrypt."
      return 1
    fi
    own_certificate="$new_cert_path.own-$(date +%Y%m%d-%H%M%S)"
    print_color "gray" "   Your own certificate for $new_domain will be kept in $own_certificate"
  fi

  # Check if a valid cert already exists for this domain — avoid rate limit hits
  local need_certbot=true
  if [[ -z "$own_certificate" && -f "$new_cert_path/fullchain.pem" ]] && \
     openssl x509 -in "$new_cert_path/fullchain.pem" -noout -checkend 0 >/dev/null 2>&1; then
    print_color "green" "ℹ️  Valid certificate already exists for $new_domain"
    read -e -p "   Force-renew anyway? (y/N): " force_renew
    [[ "$force_renew" =~ ^[Yy]$ ]] || need_certbot=false
  fi

  echo
  print_color "yellow" "⚠️  PayRam will be unavailable for ~2-3 minutes (port 80 required for cert generation)"
  read -e -p "Proceed? (y/N): " confirm
  [[ ! "$confirm" =~ ^[Yy]$ ]] && return 0

  # Email only needed when running certbot
  local le_email=""
  if [[ "$need_certbot" == true ]]; then
    while true; do
      read -e -p "Email for SSL notifications: " le_email
      [[ -z "$le_email" ]] && { print_color "red" "Email cannot be empty"; continue; }
      [[ "$le_email" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]] && break
      print_color "red" "Invalid email format"
    done
  fi

  echo

  local record="/etc/letsencrypt/renewal/$new_domain.conf"

  if [[ "$need_certbot" == true ]]; then
    if ! command -v certbot >/dev/null 2>&1; then
      print_color "yellow" "📦 Installing Certbot..."
      if ! install_certbot; then
        print_color "red" "❌ Certbot installation failed"
        return 1
      fi
      print_color "green" "   ✅ Certbot installed"
    fi
    install_certificate_script || return 1

    # certbot stops PayRam to free port 80 and starts it again. When this is
    # interrupted, or the SSH session is lost, the trap does.
    trap '"$CERTIFICATE_SCRIPT" start' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap exit_on_lost_session HUP
    if [[ -n "$own_certificate" ]]; then mv "$new_cert_path" "$own_certificate" || return 1; fi
    print_color "yellow" "🔐 Generating certificate for $new_domain (PayRam pauses meanwhile)..."
    local force_flag=""
    [[ -f "$new_cert_path/fullchain.pem" ]] && force_flag="--force-renewal"
    # shellcheck disable=SC2086
    if ! certbot certonly --standalone --non-interactive --agree-tos \
        --email "$le_email" --domains "$new_domain" $force_flag \
        --pre-hook "$CERTIFICATE_SCRIPT stop" --post-hook "$CERTIFICATE_SCRIPT start"; then
      print_color "red" "   ❌ Certificate generation failed"
      print_color "yellow" "   Common causes: domain not pointing to this server, port 80 blocked"
      print_color "yellow" "   PayRam keeps running with the configuration it had"
      if [[ -n "$own_certificate" && ! -e "$new_cert_path" ]]; then mv "$own_certificate" "$new_cert_path"; fi
      return 1   # the trap makes sure of it
    fi
    trap - EXIT INT TERM HUP
    print_color "green" "   ✅ Certificate generated"

    if ! validate_ssl_certificate "$new_cert_path"; then
      print_color "red" "❌ Certificate validation failed"
      return 1
    fi
    print_color "green" "   ✅ Certificate validated"
  fi

  local old_mode="${SSL_MODE:-}"
  hold_updater_lock || return 1
  update_ssl_in_config "$new_cert_path" "letsencrypt"
  if reconfigure_container; then
    perform_health_check || true
    if [[ "$old_mode" == "letsencrypt" && -n "$current_domain" && "$new_domain" != "$current_domain" ]] \
       && wait_until_payram_answers "$HEALTH_WAIT_MINUTES" && payram_answers payram https; then
      print_color "yellow" "🗑️  Removing old certificate for $current_domain..."
      cleanup_letsencrypt_cert "$current_domain"
    fi
    if [[ -f "$record" ]]; then
      if setup_certbot_renewal "$new_domain"; then check_certificate_renewal "$new_domain"; fi
    fi
    echo
    print_color "green" "✅ SSL updated successfully!"
    print_color "gray" "   Mode:   Let's Encrypt"
    print_color "gray" "   Domain: $new_domain"
    print_color "gray" "   Path:   $new_cert_path"
  fi
}

configure_ssl_update_custom() {
  local current_domain
  current_domain=$(get_current_ssl_domain)

  echo
  print_color "bold" "📁 Custom SSL Certificate"
  echo

  local new_domain
  if [[ -n "$current_domain" ]]; then
    read -e -p "Enter domain name [$current_domain]: " new_domain
    new_domain="${new_domain:-$current_domain}"
  else
    while true; do
      read -e -p "Enter domain name (e.g. pay.example.com): " new_domain
      [[ -n "$new_domain" ]] && break
      print_color "red" "Domain cannot be empty"
    done
  fi

  local new_cert_path="/etc/letsencrypt/live/$new_domain"

  # Same path + same mode = files replaced in-place, only a restart needed
  local same_path=false
  [[ "$new_cert_path" == "${SSL_CERT_PATH%/}" && "${SSL_MODE:-}" == "custom" ]] && same_path=true

  echo
  print_color "blue" "📋 Place your certificate files exactly here:"
  print_color "gray" "   $new_cert_path/fullchain.pem"
  print_color "gray" "   $new_cert_path/privkey.pem"
  echo
  mkdir -p "$new_cert_path"
  read -e -p "Press [Enter] once your certificate files are in place..."

  local missing_files=()
  [[ ! -f "$new_cert_path/fullchain.pem" ]] && missing_files+=("fullchain.pem")
  [[ ! -f "$new_cert_path/privkey.pem" ]]   && missing_files+=("privkey.pem")
  if [[ ${#missing_files[@]} -gt 0 ]]; then
    print_color "red" "❌ Missing files: ${missing_files[*]}"
    print_color "gray" "   Copy them to $new_cert_path/ and try again"
    return 1
  fi

  if ! validate_ssl_certificate "$new_cert_path"; then
    print_color "red" "❌ Certificate validation failed (expired, key mismatch, or invalid format)"
    return 1
  fi
  print_color "green" "   ✅ Certificate validated"

  # Same path + custom mode = cert rotated in-place, only restart needed (env unchanged)
  if [[ "$same_path" == true ]]; then
    print_color "yellow" "🔄 Certificate path unchanged — restarting container to apply new cert..."
    docker restart payram
    sleep 5
    perform_health_check
    echo
    print_color "green" "✅ Certificate updated successfully!"
    return 0
  fi

  echo
  print_color "yellow" "⚠️  PayRam will be unavailable for ~1 minute"
  read -e -p "Proceed? (y/N): " confirm
  [[ ! "$confirm" =~ ^[Yy]$ ]] && return 0

  local old_mode="${SSL_MODE:-}"
  hold_updater_lock || return 1
  update_ssl_in_config "$new_cert_path" "custom"
  if reconfigure_container; then
    perform_health_check || true
    if [[ "$old_mode" == "letsencrypt" ]]; then
      remove_certificate_job
      if [[ -n "$current_domain" && "$new_domain" != "$current_domain" ]]; then
        # Let's Encrypt's certificate goes only when PayRam runs with the new one.
        if wait_until_payram_answers "$HEALTH_WAIT_MINUTES" && payram_answers payram https; then
          cleanup_letsencrypt_cert "$current_domain"
        else
          log "WARN" "PayRam does not serve HTTPS with the new certificate, so the one for $current_domain was kept. The new certificate's files must be in $new_cert_path itself: PayRam cannot follow a link that leads outside /etc/letsencrypt."
        fi
      elif [[ -f "/etc/letsencrypt/renewal/$new_domain.conf" ]] \
           && [[ "$(openssl x509 -in "$new_cert_path/fullchain.pem" -noout -fingerprint)" != "$(openssl x509 -in "$new_cert_path/cert.pem" -noout -fingerprint 2>/dev/null)" ]]; then
        # Yours is in the same place: certbot must forget its own, or its timer puts
        # that back over yours. Deleting takes the files there with it, so yours wait
        # next to it (-L: they may have been copied over certbot's links).
        if mkdir -p "$new_cert_path.yours" && cp -pL "$new_cert_path/fullchain.pem" "$new_cert_path/privkey.pem" "$new_cert_path.yours/"; then
          cleanup_letsencrypt_cert "$new_domain"
          rm -rf "${new_cert_path:?}"
          mv "$new_cert_path.yours" "$new_cert_path"
        fi
      fi
    fi
    echo
    print_color "green" "✅ SSL updated successfully!"
    print_color "gray" "   Mode:   Custom Certificate"
    print_color "gray" "   Domain: $new_domain"
    print_color "gray" "   Path:   $new_cert_path"
  fi
}

configure_ssl_update_remove() {
  local current_domain
  current_domain=$(get_current_ssl_domain)

  echo
  print_color "bold" "🌐 Remove SSL"
  print_color "yellow" "PayRam will run on HTTP only (port 80)"
  echo

  local delete_cert="n"
  if [[ "${SSL_MODE:-}" == "letsencrypt" && -n "$current_domain" ]]; then
    read -e -p "   Also delete the Let's Encrypt certificate for '$current_domain'? (y/N): " delete_cert
  fi

  print_color "yellow" "⚠️  PayRam will be unavailable for ~1 minute"
  read -e -p "Proceed? (y/N): " confirm
  [[ ! "$confirm" =~ ^[Yy]$ ]] && return 0

  local old_mode="${SSL_MODE:-}"
  hold_updater_lock || return 1
  update_ssl_in_config "" ""
  if reconfigure_container; then
    perform_health_check || true
    if [[ "$old_mode" == "letsencrypt" ]]; then
      remove_certificate_job
      if [[ "$delete_cert" =~ ^[Yy]$ ]]; then cleanup_letsencrypt_cert "$current_domain"; fi
    fi
    echo
    print_color "green" "✅ SSL removed — PayRam running on HTTP"
    print_color "gray" "   Access: http://<your-server>"
  fi
}

configure_ssl_update() {
  # SSL configuration is not supported on macOS (testing only — runs HTTP)
  if [[ "$(uname -s)" == "Darwin" ]]; then
    print_color "yellow" "⚠️  SSL configuration is not supported on macOS."
    print_color "gray" "   macOS is for testing only — PayRam runs on HTTP (port 80)."
    return 0
  fi

  # detect_system_info sets OS_FAMILY, PACKAGE_MANAGER, SERVICE_MANAGER etc.
  # Required here because the SSL update flow bypasses the normal install workflow.
  detect_system_info

  get_payram_directories
  if ! load_configuration; then
    print_color "red" "❌ No PayRam installation found. Please install first (option 1)."
    return 1
  fi

  # The wizard recreates the container (reconfigure_container): it must keep
  # the version the container runs, not an older one config.env recorded.
  build_publish_args
  sync_image_tag_from_container
  # As an update does: never a weaker connection than PayRam runs with now, and
  # one PayRam can use. Here, because the steps below stop PayRam.
  check_database_tls_before_update || return 1
  check_database_with_new_image || return 1

  local current_domain
  current_domain=$(get_current_ssl_domain)
  local current_mode="${SSL_MODE:-}"
  local expiry=""

  echo
  print_color "blue" "╔═══════════════════════════════════════════════════════════╗"
  print_color "blue" "║               🔒 Update SSL Configuration                 ║"
  print_color "blue" "╚═══════════════════════════════════════════════════════════╝"
  echo
  print_color "bold" "Current SSL Status:"
  case "$current_mode" in
    letsencrypt)
      print_color "gray" "   Mode:    Let's Encrypt"
      print_color "gray" "   Domain:  $current_domain"
      print_color "gray" "   Path:    $SSL_CERT_PATH"
      if [[ -f "${SSL_CERT_PATH}/fullchain.pem" ]]; then
        if openssl x509 -in "${SSL_CERT_PATH}/fullchain.pem" -noout -checkend 0 >/dev/null 2>&1; then
          expiry=$(openssl x509 -in "${SSL_CERT_PATH}/fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2)
          print_color "green" "   Expires: $expiry ✅"
        else
          print_color "red" "   Status:  EXPIRED ❌ — renewal needed"
        fi
      fi
      ;;
    custom)
      print_color "gray" "   Mode:    Custom Certificate"
      print_color "gray" "   Domain:  $current_domain"
      print_color "gray" "   Path:    $SSL_CERT_PATH"
      if [[ -f "${SSL_CERT_PATH}/fullchain.pem" ]]; then
        if openssl x509 -in "${SSL_CERT_PATH}/fullchain.pem" -noout -checkend 0 >/dev/null 2>&1; then
          expiry=$(openssl x509 -in "${SSL_CERT_PATH}/fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2)
          print_color "green" "   Expires: $expiry ✅"
        else
          print_color "red" "   Status:  EXPIRED ❌"
        fi
      fi
      ;;
    *)
      print_color "gray" "   Mode:    No SSL (HTTP only)"
      ;;
  esac

  echo
  print_color "green" "What do you want to do?"
  echo
  print_color "yellow" "1) 🔒 Let's Encrypt (auto certificate)"
  print_color "yellow" "2) 📁 Custom certificate"
  print_color "yellow" "3) 🌐 Remove SSL (HTTP only)"
  print_color "yellow" "4) ↩️  Back"
  echo

  while true; do
    read -e -p "Select option (1-4): " choice
    case $choice in
      1) configure_ssl_update_letsencrypt; break ;;
      2) configure_ssl_update_custom; break ;;
      3) configure_ssl_update_remove; break ;;
      4) return 0 ;;
      *) print_color "red" "Please select 1-4" ;;
    esac
  done
}

# Environment reset
reset_payram_environment() {
  get_payram_directories
  print_color "red" "🚨 CRITICAL WARNING: Complete PayRam Environment Reset"
  echo
  print_color "yellow" "This will permanently delete ALL PayRam data including:"
  print_color "red" "  💀 PayRam container and ALL persistent data"
  print_color "red" "  🔑 The keys folder with the install key (hot wallet access lost forever)"
  print_color "red" "  🗄️  Database data (transaction history, configurations)"
  print_color "red" "  📄 Configuration files and custom SSL certificates"
  print_color "red" "  🔒 Let's Encrypt certificates and renewal settings"
  print_color "red" "  🐳 All PayRam Docker images"
  print_color "red" "  📋 Cron jobs and renewal tasks"
  print_color "gray" "  Not the backups of earlier updates in $PAYRAM_HOME/.payram-backups"
  echo
  
  print_color "red" "🔥 Hot Wallet Impact:"
  print_color "red" "  • Any funds in hot wallet will become PERMANENTLY INACCESSIBLE"
  print_color "red" "  • Install key deletion = no way to decrypt hot wallet private keys"
  print_color "red" "  • This action CANNOT be undone - backup first!"
  echo
  
  # Show what will be deleted
  
  print_color "blue" "📋 DETAILED REMOVAL PREVIEW:"
  echo
  print_color "yellow" "🐳 Docker Components:"
  local container_count=$(docker ps -a --filter "name=^payram$" --format "{{.Names}}" 2>/dev/null | wc -l)
  local image_count=$(docker images --filter=reference='payramapp/payram' -q 2>/dev/null | wc -l)
  print_color "gray" "  • PayRam container: $([ $container_count -gt 0 ] && echo "✅ Found (will remove)" || echo "❌ Not found")"
  print_color "gray" "  • PayRam images: $([ $image_count -gt 0 ] && echo "✅ Found $image_count image(s) (will remove)" || echo "❌ Not found")"
  echo
  
  print_color "yellow" "📁 File System Components:"
  print_color "gray" "  • Config directory: $PAYRAM_INFO_DIR"
  [[ -d "$PAYRAM_INFO_DIR" ]] && print_color "gray" "    └─ Status: ✅ Exists ($(du -sh "$PAYRAM_INFO_DIR" 2>/dev/null | cut -f1) - will remove)" || print_color "gray" "    └─ Status: ❌ Not found"
  if [[ -d "$PAYRAM_INFO_DIR" ]]; then
    [[ -d "$PAYRAM_INFO_DIR/aes" ]] && print_color "gray" "    └─ AES keys (before v3.14): ✅ Found (will remove)" || print_color "gray" "    └─ AES keys (before v3.14): ❌ Not found"
    [[ -f "$PAYRAM_INFO_DIR/config.env" ]] && print_color "gray" "    └─ Config file: ✅ Found (will remove)" || print_color "gray" "    └─ Config file: ❌ Not found"
  fi
  echo
  
  print_color "gray" "  • Data directory: $PAYRAM_CORE_DIR"
  [[ -d "$PAYRAM_CORE_DIR" ]] && print_color "gray" "    └─ Status: ✅ Exists ($(du -sh "$PAYRAM_CORE_DIR" 2>/dev/null | cut -f1) - will remove)" || print_color "gray" "    └─ Status: ❌ Not found"
  if [[ -d "$PAYRAM_CORE_DIR" ]]; then
    [[ -d "$PAYRAM_CORE_DIR/db" ]] && print_color "gray" "    └─ Database: ✅ Found (will remove)" || print_color "gray" "    └─ Database: ❌ Not found"
    [[ -d "$PAYRAM_CORE_DIR/keys" ]] && print_color "gray" "    └─ Keys folder (install key): ✅ Found (will remove)" || print_color "gray" "    └─ Keys folder (install key): ❌ Not found"
    [[ -d "$PAYRAM_CORE_DIR/logs" ]] && print_color "gray" "    └─ Logs: ✅ Found (will remove)" || print_color "gray" "    └─ Logs: ❌ Not found"
  fi
  echo
  
  print_color "yellow" "🔒 SSL/TLS Components:"
  print_color "gray" "  • Let's Encrypt certificates: /etc/letsencrypt/"
  if [[ -d "/etc/letsencrypt" ]] && [[ "$(find /etc/letsencrypt -name "*.pem" 2>/dev/null | wc -l)" -gt 0 ]]; then
    local cert_count=$(find /etc/letsencrypt -name "*.pem" 2>/dev/null | wc -l)
    print_color "gray" "    └─ Status: ✅ Found $cert_count certificate files (will remove)"
    while IFS= read -r domain_dir; do
      domain="$(basename "$domain_dir")"
      print_color "gray" "    └─ Domain: $domain"
    done < <(find /etc/letsencrypt/live -mindepth 1 -maxdepth 1 -type d -name "*.*" 2>/dev/null | head -3)
  else
    print_color "gray" "    └─ Status: ❌ No certificates found"
  fi
  echo
  
  print_color "gray" "  • Renewal cron jobs: /etc/cron.d/payram-*"
  local cron_count=$(find /etc/cron.d -name "payram-*" 2>/dev/null | wc -l)
  [[ $cron_count -gt 0 ]] && print_color "gray" "    └─ Status: ✅ Found $cron_count cron job(s) (will remove)" || print_color "gray" "    └─ Status: ❌ Not found"
  echo
  
  print_color "yellow" "🚨💾 CRITICAL: Last Chance Backup Commands:"
  print_color "gray" "  # Complete backup (recommended)"
  print_color "gray" "  tar -czf payram-complete-backup-$(date +%Y%m%d-%H%M%S).tar.gz \\"
  print_color "gray" "      ~/.payraminfo ~/.payram-core /etc/letsencrypt 2>/dev/null"
  print_color "gray" "  "
  print_color "gray" "  # Database only backup"
  print_database_backup_hint "payram-db-backup-$(date +%Y%m%d-%H%M%S).sql"
  echo
  
  print_color "red" "⚠️  This is your FINAL WARNING - ALL DATA WILL BE PERMANENTLY LOST!"
  echo
  
  read -e -p "Are you absolutely sure? Type 'DELETE' to confirm: " confirmation
  if [[ "$confirmation" != "DELETE" ]]; then
    log "INFO" "Reset cancelled by user"
    return 0
  fi
  echo
  
  print_color "red" "🔥 Starting complete PayRam environment removal..."
  echo
  
  # Stop and remove container
  log "INFO" "Step 1/7: Stopping and removing PayRam container..."
  if docker ps --filter "name=^payram$" --format "{{.Names}}" 2>/dev/null | grep -q "payram"; then
    docker stop payram &>/dev/null || true
    print_color "green" "  ✅ Container stopped"
  fi
  if docker ps -a --filter "name=^payram$" --format "{{.Names}}" 2>/dev/null | grep -q "payram"; then
    docker rm -v payram &>/dev/null || true
    print_color "green" "  ✅ Container removed"
  fi
  
  # Remove Docker images
  log "INFO" "Step 2/7: Removing PayRam Docker images..."
  {
    imgs="$(docker images --filter=reference='payramapp/payram' -q)"
    if [[ -n "$imgs" ]]; then
      # shellcheck disable=SC2086
      docker rmi -f $imgs &>/dev/null
      print_color "green" "  ✅ Docker images removed"
    else
      print_color "yellow" "  ⚠️  No PayRam images found"
    fi
  } || print_color "yellow" "  ⚠️  Some images may still be in use"
  
  # Skip removing data directories here; will remove at Step 6 after using config
  log "INFO" "Step 3/7: Skipping data/config directory removal until Step 7..."
  
  # Remove Let's Encrypt certificates (for configured domain only)
  log "INFO" "Step 4/7: Removing Let's Encrypt certificates..."
  local removed_certs=false
  # Try to source existing config to get SSL_MODE and SSL_CERT_PATH if available
  if [[ -f "$PAYRAM_INFO_DIR/config.env" ]]; then
    # shellcheck disable=SC1090
    source "$PAYRAM_INFO_DIR/config.env"
  fi
  if [[ "${SSL_MODE:-}" == "letsencrypt" && -n "${SSL_CERT_PATH:-}" ]]; then
    # Normalize and extract domain from SSL_CERT_PATH (expecting /etc/letsencrypt/live/<domain>)
    local cert_path_normalized="${SSL_CERT_PATH%/}"
    local domain_name
    domain_name="$(basename "$cert_path_normalized")"
    if [[ -n "$domain_name" && -d "/etc/letsencrypt/live/$domain_name" ]]; then
      if command -v certbot >/dev/null 2>&1; then
        if certbot delete --cert-name "$domain_name" --non-interactive --quiet; then
          print_color "green" "  ✅ Removed Let's Encrypt certificate for domain: $domain_name"
          removed_certs=true
        else
          print_color "yellow" "  ⚠️  Failed to delete cert via certbot for domain: $domain_name"
          print_color "gray" "     You may remove manually: certbot delete --cert-name $domain_name"
        fi
      else
        print_color "yellow" "  ⚠️  Certbot not found; skipping certificate deletion for $domain_name"
        print_color "gray" "     Install certbot or remove manually under /etc/letsencrypt/{live,archive,renewal}"
      fi
    else
      print_color "yellow" "  ⚠️  SSL_CERT_PATH points to a non-existent domain directory: $SSL_CERT_PATH"
    fi
  else
    print_color "yellow" "  ⚠️  No Let's Encrypt configuration detected for this installation"
  fi

  # Always remove PayRam-related renewal hooks if present
  if [[ -f "/etc/letsencrypt/renewal-hooks/deploy/payram-restart" ]]; then
    rm -f "/etc/letsencrypt/renewal-hooks/deploy/payram-restart" &>/dev/null || true
    removed_certs=true
  fi
  find /etc/letsencrypt/renewal-hooks -name "*payram*" -delete &>/dev/null || true

  if [[ "$removed_certs" == true ]]; then
    print_color "green" "  ✅ Certificate artifacts cleaned (domain and/or hooks)"
  fi
  
  # Remove cron jobs
  log "INFO" "Step 5/7: Removing PayRam cron jobs..."
  local removed_cron=false

  if [[ "$OS_FAMILY" == "macos" ]]; then
    # macOS: renewal was written to user crontab (no /etc/cron.d/ on macOS)
    # Match on 'certbot.*restart payram' to avoid removing other certbot crons
    if su - "$ORIGINAL_USER" -c "crontab -l 2>/dev/null" | grep -qE 'certbot.*restart payram'; then
      su - "$ORIGINAL_USER" -c "crontab -l 2>/dev/null | grep -vE 'certbot.*restart payram' | crontab -"
      print_color "green" "  ✅ Removed PayRam certbot renewal from user crontab"
      removed_cron=true
    fi
  else
    # Linux: remove from /etc/cron.d/
    for cron_file in /etc/cron.d/payram-*; do
      if [[ -f "$cron_file" ]]; then
        rm -f "$cron_file" &>/dev/null || true
        print_color "green" "  ✅ Removed cron job: $(basename "$cron_file")"
        removed_cron=true
      fi
    done
  fi

  rm -f "$CERTIFICATE_JOB_ALPINE" "$CERTIFICATE_SCRIPT" "$CERTIFICATE_STOPPED"

  if [[ "$removed_cron" == false ]]; then
    print_color "yellow" "  ⚠️  No PayRam cron jobs found"
  fi
  
  # Remove PayRam Updater service
  log "INFO" "Step 6/7: Removing PayRam Updater..."
  local updater_uninstall_url="https://raw.githubusercontent.com/PayRam/payram-updates/main/setup_payram_updater.sh"
  if curl -fsSL --connect-timeout 10 --max-time 60 "$updater_uninstall_url" 2>/dev/null | QUIET=true bash -s -- --uninstall --yes --remove-backups 2>/dev/null; then
    print_color "green" "  ✅ PayRam Updater removed"
  else
    # Manual fallback cleanup — check every known artifact, not just the main binary
    local updater_artifacts_found=false
    if [[ -f /usr/local/bin/payram-updater ]] || \
       [[ -f /usr/local/bin/payram-updater-launcher ]] || \
       [[ -f /etc/systemd/system/payram-updater.service ]] || \
       [[ -f /Library/LaunchDaemons/com.payram.updater.plist ]] || \
       [[ -d /var/lib/payram-updater ]] || \
       [[ -d /var/lib/payram/backups ]] || \
       [[ -f /etc/payram/updater.env ]]; then
      updater_artifacts_found=true
    fi

    if [[ "$updater_artifacts_found" == true ]]; then
      # Stop and disable service (Linux systemd or macOS launchd)
      if command -v systemctl &>/dev/null; then
        systemctl stop payram-updater 2>/dev/null || true
        systemctl disable payram-updater 2>/dev/null || true
        rm -f /etc/systemd/system/payram-updater.service 2>/dev/null || true
        systemctl daemon-reload 2>/dev/null || true
      elif [[ -f /Library/LaunchDaemons/com.payram.updater.plist ]]; then
        launchctl unload /Library/LaunchDaemons/com.payram.updater.plist 2>/dev/null || true
        rm -f /Library/LaunchDaemons/com.payram.updater.plist 2>/dev/null || true
      fi
      # Remove binaries and config
      rm -f /usr/local/bin/payram-updater /usr/local/bin/payram-updater-launcher 2>/dev/null || true
      rm -rf /var/lib/payram-updater 2>/dev/null || true
      rm -rf /var/lib/payram/backups 2>/dev/null || true
      rm -f /etc/payram/updater.env 2>/dev/null || true
      rmdir /etc/payram 2>/dev/null || true
      rmdir /var/lib/payram 2>/dev/null || true

      # Verify all artifacts are actually gone
      local updater_leftover=false
      for artifact in \
        /usr/local/bin/payram-updater \
        /usr/local/bin/payram-updater-launcher \
        /etc/systemd/system/payram-updater.service \
        /Library/LaunchDaemons/com.payram.updater.plist \
        /var/lib/payram-updater \
        /var/lib/payram/backups \
        /etc/payram/updater.env; do
        if [[ -e "$artifact" ]]; then
          print_color "red" "  ❌ Artifact still present after cleanup: $artifact"
          updater_leftover=true
        fi
      done

      if [[ "$updater_leftover" == true ]]; then
        print_color "yellow" "  ⚠️  PayRam Updater partially removed — some artifacts remain"
      else
        print_color "green" "  ✅ PayRam Updater removed (manual cleanup)"
      fi
    else
      print_color "yellow" "  ⚠️  PayRam Updater not found or already removed"
    fi
  fi
  
  # Remove PayRam data directories at the end (after cert cleanup and cron removal)
  log "INFO" "Step 7/7: Removing PayRam data directories..."
  if [[ -d "$PAYRAM_CORE_DIR" ]]; then
    rm -rf "$PAYRAM_CORE_DIR"
    print_color "green" "  ✅ Data directory removed: $PAYRAM_CORE_DIR"
  else
    print_color "yellow" "  ⚠️  Data directory not found: $PAYRAM_CORE_DIR"
  fi
  # macOS: also remove named Docker volumes used for postgres and logs
  if [[ "$OS_FAMILY" == "macos" ]]; then
    if docker volume rm payram-postgres-data 2>/dev/null; then
      print_color "green" "  ✅ Named Docker volume removed (payram-postgres-data)"
    fi
  fi
  
  if [[ -d "$PAYRAM_INFO_DIR" ]]; then
    rm -rf "$PAYRAM_INFO_DIR"
    print_color "green" "  ✅ Config directory removed: $PAYRAM_INFO_DIR"
  else
    print_color "yellow" "  ⚠️  Config directory not found: $PAYRAM_INFO_DIR"
  fi
  
  # Final cleanup and summary
  log "INFO" "Final cleanup and verification..."
  
  # Verify removal
  local cleanup_success=true
  
  if docker ps -a --filter "name=^payram$" --format "{{.Names}}" 2>/dev/null | grep -q "payram"; then
    print_color "red" "  ❌ Container still exists"
    cleanup_success=false
  fi
  
  if [[ -d "$PAYRAM_CORE_DIR" ]] || [[ -d "$PAYRAM_INFO_DIR" ]]; then
    print_color "red" "  ❌ Some directories still exist"
    cleanup_success=false
  fi
  
  echo
  if [[ "$cleanup_success" == true ]]; then
    print_color "green" "🎉 PayRam environment reset completed successfully!"
    print_color "green" "✅ All PayRam components have been removed"
    echo
    print_color "blue" "📋 Summary of actions performed:"
    print_color "gray" "  • Docker containers and images removed"
    print_color "gray" "  • Configuration and data directories deleted"
    print_color "gray" "  • Install key and keys folder permanently deleted"
    print_color "gray" "  • Certificate renewal hooks removed"
    print_color "gray" "  • Cron jobs cleaned up"
    if [[ -d "$PAYRAM_HOME/.payram-backups" ]]; then
      print_color "yellow" "  • Kept: the backups of earlier updates in $PAYRAM_HOME/.payram-backups, with the database and the install key. Delete that folder if you do not need them."
    fi
    echo
    print_color "yellow" "💡 To reinstall PayRam, run:"
    print_color "gray" "   $(build_remote_command sudo)"
  else
    print_color "red" "❌ Reset completed with some issues"
    print_color "yellow" "Some components may need manual removal"
    print_color "gray" "Check the messages above for details"
  fi
  
  echo
  log "SUCCESS" "PayRam environment reset process complete"
}

# Function to detect public IP address with robust error handling
get_public_ip() {
  local public_ip=""
  
  # Set strict error handling for this function only
  set +e  # Don't exit on error
  
  # Try multiple services for reliability
  local ip_services=(
    "https://ipinfo.io/ip"
    "https://ip.seeip.org"
    "https://ifconfig.me/ip"
    "https://api.ipify.org"
    "https://checkip.amazonaws.com"
  )
  
  # Check if curl or wget is available
  local has_curl=false
  local has_wget=false
  
  if command -v curl >/dev/null 2>&1; then
    has_curl=true
  fi
  
  if command -v wget >/dev/null 2>&1; then
    has_wget=true
  fi
  
  # If neither curl nor wget is available, skip web-based detection
  if [[ "$has_curl" == false && "$has_wget" == false ]]; then
    # Try fallback method only
    if command -v ip >/dev/null 2>&1; then
      public_ip=$(ip route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="src") print $(i+1); exit}' 2>/dev/null || echo "")
      if [[ -n "$public_ip" ]] && [[ "$public_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        echo "$public_ip"
        return 0
      fi
    fi
    echo ""
    return 1
  fi
  
  # Try web services
  for service in "${ip_services[@]}"; do
    if [[ "$has_curl" == true ]]; then
      # Use curl with comprehensive error handling
      public_ip=$(curl -s --connect-timeout 5 --max-time 10 --retry 1 --fail "$service" 2>/dev/null | head -1 | grep -oE '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' || echo "")
    elif [[ "$has_wget" == true ]]; then
      # Use wget with comprehensive error handling  
      public_ip=$(wget -qO- --timeout=10 --tries=1 "$service" 2>/dev/null | head -1 | grep -oE '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' || echo "")
    fi
    
    # Validate the IP format more strictly
    if [[ -n "$public_ip" ]] && [[ "$public_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
      # Additional validation: check IP ranges
      local IFS='.'
      local ip_parts=($public_ip)
      local valid_ip=true
      
      # Check each octet is within valid range (0-255)
      for part in "${ip_parts[@]}"; do
        if [[ $part -gt 255 || $part -lt 0 ]]; then
          valid_ip=false
          break
        fi
      done
      
      # Check for private/reserved ranges
      local first_octet=${ip_parts[0]}
      local second_octet=${ip_parts[1]}
      
      # Skip private/reserved IPs
      if [[ $first_octet -eq 10 ]] || \
         [[ $first_octet -eq 172 && $second_octet -ge 16 && $second_octet -le 31 ]] || \
         [[ $first_octet -eq 192 && $second_octet -eq 168 ]] || \
         [[ $first_octet -eq 127 ]] || \
         [[ $first_octet -eq 0 ]] || \
         [[ $first_octet -ge 224 ]]; then
        valid_ip=false
      fi
      
      if [[ "$valid_ip" == true ]]; then
        echo "$public_ip"
        return 0
      fi
    fi
    
    # Clear the variable for next iteration
    public_ip=""
  done
  
  # Fallback: try to get IP from network interface (but only for local network awareness)
  if command -v ip >/dev/null 2>&1; then
    local local_ip=""
    local_ip=$(ip route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="src") print $(i+1); exit}' 2>/dev/null || echo "")
    if [[ -n "$local_ip" ]] && [[ "$local_ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
      # Only return local IP if it's not a private range (unlikely but possible)
      local IFS='.'
      local ip_parts=($local_ip)
      local first_octet=${ip_parts[0]}
      local second_octet=${ip_parts[1]}
      
      # If it's not a private IP, return it
      if [[ $first_octet -ne 10 ]] && \
         [[ ! ($first_octet -eq 172 && $second_octet -ge 16 && $second_octet -le 31) ]] && \
         [[ ! ($first_octet -eq 192 && $second_octet -eq 168) ]] && \
         [[ $first_octet -ne 127 ]] && \
         [[ $first_octet -ne 0 ]] && \
         [[ $first_octet -lt 224 ]]; then
        echo "$local_ip"
        return 0
      fi
    fi
  fi
  
  # If all fails, return empty
  echo ""
  return 1
}

# Function to display access URLs with robust error handling
display_access_urls() {
  local public_ip=""
  
  # Safely attempt to get public IP with error handling
  set +e  # Don't exit on error
  public_ip=$(get_public_ip 2>/dev/null || echo "")
  set -e  # Re-enable exit on error
  ACCESS_PUBLIC_IP="$public_ip"   # for the sign-up link (find_signup_address)
  
  echo
  print_color "green" "🌐 PayRam Access URLs:"
  echo
  
  # Check if SSL is configured (domain name set or SSL certificates exist)
  local ssl_enabled=false
  if [[ -n "${DOMAIN_NAME:-}" && "${DOMAIN_NAME}" != "" ]] || compgen -G "/etc/letsencrypt/live/*/fullchain.pem" > /dev/null 2>&1; then
    ssl_enabled=true
  fi
  
  # Public access - show only if we have a valid public IP
  if [[ -n "$public_ip" && "$public_ip" != "ERROR" ]]; then
    print_color "blue" "🌍 Public Access (from anywhere):"
    
    if [[ "$ssl_enabled" == "true" ]]; then
      print_color "gray" "  • Web Interface + API: https://$public_ip/"
    else
      print_color "gray" "  • Web Interface + API: http://$public_ip/"
    fi
  else
    print_color "yellow" "🔍 Public IP Detection:"
    print_color "gray" "  • Could not detect public IP automatically"
    print_color "gray" "  • This is normal for private networks or if internet is unavailable"
    print_color "gray" "  • To check manually: curl -s ifconfig.me"
    print_color "gray" "  • Public access (if available): http://YOUR_PUBLIC_IP/login"
    echo
    print_color "blue" "💡 Alternative Access Methods:"
    print_color "gray" "  • Access locally via http://localhost/login"
    print_color "gray" "  • Set up port forwarding if behind NAT/firewall"
    print_color "gray" "  • Configure a domain name for external access"
  fi
  echo
  
  # Domain access (if configured) - safely check for domain variable
  if [[ -n "${DOMAIN_NAME:-}" && "${DOMAIN_NAME}" != "" ]]; then
    print_color "blue" "🏷️  Domain Access (SSL enabled):"
    print_color "gray" "  • Web Interface + API: https://$DOMAIN_NAME/"
    echo
  fi
}

# Function to print colored text
print_color() {
  case "$1" in
    "green") echo -e "\033[0;32m$2\033[0m" ;;
    "red") echo -e "\033[0;31m$2\033[0m" ;;
    "yellow") echo -e "\033[0;33m$2\033[0m" ;;
    "blue") echo -e "\033[0;34m$2\033[0m" ;;
    "gray") echo -e "\033[0;90m$2\033[0m" ;;
    "bold") echo -e "\033[1m$2\033[0m" ;;
    "magenta") echo -e "\033[0;35m$2\033[0m" ;;
    "cyan") echo -e "\033[0;36m$2\033[0m" ;;
    *) echo "$2" ;;
  esac
}

# Post-install firewall notice with AI prompt
display_firewall_notice() {
  # Determine which ports to highlight based on SSL config
  local port_list=""
  local port_short=""
  if [[ -n "${SSL_CERT_PATH:-}" ]]; then
    port_list="443"
    port_short="443"
  else
    port_list="80"
    port_short="80"
  fi

  # DB context for AI prompt
  local db_context=""
  if database_is_bundled; then
    db_context="containerized PostgreSQL (runs inside Docker)"
  else
    db_context="external PostgreSQL at ${DB_HOST:-unknown}"
  fi

  # SSL context for AI prompt
  local ssl_context=""
  case "${SSL_MODE:-}" in
    letsencrypt) ssl_context="Let's Encrypt SSL (auto-generated certificate)" ;;
    custom)      ssl_context="custom SSL certificate" ;;
    *)           ssl_context="no SSL (HTTP only)" ;;
  esac

  # Get public IP (reuse existing function)
  local public_ip=""
  set +e
  public_ip=$(get_public_ip 2>/dev/null || echo "")
  set -e
  local ip_display="${public_ip:-<your-server-ip>}"

  echo
  print_color "blue" "╔═══════════════════════════════════════════════════════════╗"
  print_color "blue" "║              🌐 Internet Accessibility Check              ║"
  print_color "blue" "╚═══════════════════════════════════════════════════════════╝"
  echo
  print_color "green" "✅ PayRam is up and running on this server."
  echo
  print_color "red" "🚨 ACTION REQUIRED: Your VPS firewall may be blocking ports $port_short."
  print_color "red" "   This is NOT a PayRam issue — PayRam is working correctly."
  print_color "red" "   Until these ports are opened in your cloud provider's firewall,"
  print_color "red" "   PayRam will NOT be accessible from the internet."
  echo
  print_color "blue" "💡 Copy the prompt below and paste it into ChatGPT or Claude:"
  print_color "gray" "   (Select all the text inside the box)"
  echo
  print_color "gray" "   ┌──────────────────────────────────────────────────────────────┐"
  print_color "gray" "   │ I just installed PayRam (crypto payment gateway) on my VPS   │"
  print_color "gray" "   │ at IP: $ip_display                                            │"
  print_color "gray" "   │                                                              │"
  print_color "gray" "   │ Setup details:                                               │"
  print_color "gray" "   │  • SSL:      $ssl_context"
  print_color "gray" "   │  • Database: $db_context"
  print_color "gray" "   │  • Ports needed: $port_short                              │"
  print_color "gray" "   │                                                              │"
  print_color "gray" "   │ Can you ask me which VPS/cloud provider I'm using and guide  │"
  print_color "gray" "   │ me step by step to open these ports so PayRam is reachable   │"
  print_color "gray" "   │ from the internet?                                           │"
  print_color "gray" "   │                                                              │"
  print_color "gray" "   │ PayRam MCP (for AI tools): https://payram.com/mcp            │"
  print_color "gray" "   └──────────────────────────────────────────────────────────────┘"
  echo
  print_color "blue" "   🔗 ChatGPT → https://chat.openai.com"
  print_color "blue" "   🔗 Claude  → https://claude.ai"
  echo
  print_color "cyan" "   📌 Note: If you're testing on a local machine, you can safely ignore"
  print_color "cyan" "      this message — local access works fine without opening firewall ports."
  print_color "cyan" "      This only matters if you're deploying on a cloud VPS for production."
  echo
}

# Welcome banner with ASCII art
display_welcome_banner() {
  clear 2>/dev/null || true
  echo
  print_color "cyan" "╔═════════════════════════════════════════════════════════════════╗"
  print_color "cyan" "║                                                                 ║"
  print_color "yellow" "║  💰 ████   ███   █   █ ████   ███  █   █  💎  Crypto Gateway  ║"
  print_color "yellow" "║  ₿  █   █ █   █  █   █ █   █ █   █ ██ ██  🚀                   ║"
  print_color "yellow" "║  ⚡ ████  █████  █████ ████  █████ █ █ █  💸  Self-Hosted     ║"
  print_color "yellow" "║  🌟 █     █   █      █ █   █ █   █ █   █  💰                   ║"
  print_color "yellow" "║  🔥 █     █   █      █ █   █ █   █ █   █  ₿   No middleman    ║"
  print_color "cyan" "║                                                                 ║"
  print_color "magenta" "║                    🚀 Welcome to PayRam Setup! 🚀             ║"
  print_color "cyan" "║                                                                 ║"
  print_color "green" "║    💰 Self-hosted crypto payment gateway with encryption 💰    ║"
  print_color "blue" "║    ⚡ Bitcoin, Ethereum, USDT, USDC, TRX & more ⚡            ║"
  print_color "yellow" "║    🔐 Enterprise-grade security with AES-256 encryption 🔒     ║"
  print_color "cyan" "║                                                                 ║"
  print_color "cyan" "╚═════════════════════════════════════════════════════════════════╝"
  echo
  print_color "bold" "🎉 Welcome to PayRam Universal Setup Script v3!"
  echo
  print_color "blue" "🚀 Setting up your crypto payment gateway with:"
  print_color "gray" "   • ❄️  Cold wallet security (keys never stored)"
  print_color "gray" "   • 🔥 Hot wallet for operations (minimal funds)"
  print_color "gray" "   • 💳 Smart sweep deposits (no key storage)"
  print_color "gray" "   • 🔐 AES-256 encryption for hot wallet keys"
  print_color "gray" "   • 🌐 Multi-platform support (Linux, macOS)"
  print_color "gray" "   • 🔒 SSL/TLS with Let's Encrypt automation"
  echo
  print_color "yellow" "💡 PayRam Philosophy: Minimal key storage = Maximum security"
  echo

  if [[ "$(uname -s)" == "Darwin" ]]; then
    echo
    print_color "red" "╔══════════════════════════════════════════════════════════╗"
    print_color "red" "║                !!! IMPORTANT WARNING !!!                 ║"
    print_color "red" "║                                                          ║"
    print_color "red" "║           macOS is for TESTING PURPOSES ONLY.            ║"
    print_color "red" "║    For production: use a dedicated Ubuntu/Debian VPS.    ║"
    print_color "red" "╚══════════════════════════════════════════════════════════╝"
    echo
  fi

  sleep 3
}

# Installs or updates the PayRam Updater service. Returns non-zero when it
# could not, after printing the command that installs it by hand; the caller
# decides whether that stops the run.
install_payram_updater() {
  echo
  print_color "blue" "🔄 Installing PayRam Updater..."

  local updater_script_url="https://raw.githubusercontent.com/PayRam/payram-updates/main/setup_payram_updater.sh"

  if ! command -v curl >/dev/null 2>&1; then
    print_color "yellow" "   ⚠️  curl not found, so the updater cannot be downloaded. Install curl, then:"
    print_color "gray" "   curl -fsSL $updater_script_url | sudo bash"
    echo
    return 1
  fi

  local updater_tmp
  updater_tmp="$(mktemp)"

  print_color "gray" "   Downloading..."
  if ! curl --fail --location --silent --connect-timeout 10 --max-time 60 \
      "$updater_script_url" -o "$updater_tmp" 2>/dev/null; then
    rm -f "$updater_tmp"
    print_color "yellow" "   ⚠️  Download failed. Install manually:"
    print_color "gray" "   curl -fsSL $updater_script_url | sudo bash"
    echo
    return 1
  fi

  print_color "gray" "   Installing..."
  # The installer's own output is kept aside and shown only when it fails.
  local updater_log
  updater_log="$(mktemp)"
  local enable_svc="true"
  if [[ "$OS_FAMILY" == "macos" || "$(uname -s)" == "Darwin" ]]; then
    enable_svc="false"
  fi
  if FORCE_REINSTALL=true QUIET=true ENABLE_SERVICE="$enable_svc" INIT_FLAGS="--no-autoupdate" \
      bash "$updater_tmp" >"$updater_log" 2>&1; then
    rm -f "$updater_tmp" "$updater_log"
    print_color "green" "   ✅ PayRam Updater installed"
  else
    rm -f "$updater_tmp"
    print_color "yellow" "   ⚠️  Updater installation failed. Its last lines:"
    tail -n 15 "$updater_log" | sed 's/^/      /'
    rm -f "$updater_log"
    print_color "yellow" "   Install manually:"
    print_color "gray" "   curl -fsSL $updater_script_url | sudo bash"
    echo
    return 1
  fi
  echo
}

# ask_auto_update: on a new install, whether PayRam's releases may install by
# themselves. Sets AUTO_UPDATE to yes or no. PAYRAM_AUTO_UPDATE=yes|no answers
# it. Nobody is asked with --unattended, so there it stays off unless that
# variable says yes; nor on macOS, where the updater does not run as a service.
ask_auto_update() {
  AUTO_UPDATE=no
  if [[ "$OS_FAMILY" == "macos" || "$(uname -s)" == "Darwin" ]]; then return 0; fi
  case "$(tr '[:upper:]' '[:lower:]' <<<"${PAYRAM_AUTO_UPDATE:-}")" in
    yes|y|true|on|1) AUTO_UPDATE=yes; return 0 ;;
    no|n|false|off|0) return 0 ;;
    "") ;;
    # Someone tried to answer: never guess yes.
    *) log "WARN" "PAYRAM_AUTO_UPDATE is \"$PAYRAM_AUTO_UPDATE\"; use yes or no. Automatic updates stay off"; return 0 ;;
  esac
  if [[ "$UNATTENDED" == true ]]; then return 0; fi
  if [[ "$ASSUME_YES" == true ]]; then AUTO_UPDATE=yes; return 0; fi

  echo
  print_color "blue" "🔄 Automatic updates"
  print_color "gray" "   New PayRam releases install by themselves about a day after they come out."
  print_color "gray" "   PayRam is backed up first, and goes back to the version you had if the new one does not start."
  print_color "gray" "   A release that needs your attention always waits for you."
  print_color "gray" "   Change this any time: sudo payram-updater auto-update on (or off). From v3.15 also in the dashboard's Settings."
  local answer
  while true; do
    if ! read -e -p "Install new releases automatically? [Y/n]: " answer; then return 0; fi
    case "$(tr '[:upper:]' '[:lower:]' <<<"$answer")" in
      ""|y|yes) AUTO_UPDATE=yes; return 0 ;;
      n|no) return 0 ;;
      *) print_color "red" "Please answer y or n" ;;
    esac
  done
}

# apply_auto_update: gives the installed updater the answer. PayRam already
# runs, so a failure is a note, never a failed install. "no" is passed on too:
# the updater's settings can be left from an earlier install on this server. An
# older updater does not know the command, and there it is off anyway.
apply_auto_update() {
  local updater="${UPDATER_BIN:-/usr/local/bin/payram-updater}"
  local answer
  if [[ "${AUTO_UPDATE:-no}" != yes ]]; then
    if ! "$updater" auto-update off >/dev/null 2>&1 && "$updater" auto-update status 2>/dev/null | grep -q "^Automatic updates: on"; then
      log "WARN" "Automatic updates are still on from an earlier install and could not be turned off. Run: sudo payram-updater auto-update off"
    fi
    return 0
  fi
  if answer="$("$updater" auto-update on 2>/dev/null)"; then
    if grep -q "untrusted_policy" <<<"$answer"; then
      log "WARN" "Automatic updates are on, but this updater cannot confirm PayRam's list of versions, so nothing installs by itself yet. See: payram-updater auto-update status"
    else
      print_color "green" "   ✅ Automatic updates are on"
    fi
  else
    log "WARN" "Automatic updates could not be turned on. Run: sudo payram-updater auto-update on"
  fi
  echo
}

# install_updater_or_warn: after an update, PayRam is already running on the
# new version and an older updater keeps updating it, so a failed updater
# install is a warning (with the command to run) and the update still succeeds.
install_updater_or_warn() {
  if install_payram_updater; then
    sync_updater_database_ca
    return 0
  fi
  sync_updater_database_ca
  log "WARN" "PayRam is updated, but the latest PayRam Updater could not be installed. Dashboard updates keep working with the current one; install the latest with the command above."
  return 0
}

# Success completion banner
display_success_banner() {
  echo
  print_color "green" "🎉 ═════════════════════════════════════════════════════════════════════════════════════════════════ 🎉"
  echo
  print_color "yellow" "    ____  _____  ______  ___    __  ___                                                                         "
  print_color "yellow" "   / __ \/   \ \/ / __ \/   |  /  |/  /                                                                         "
  print_color "yellow" "  / /_/ / /| |\  / /_/ / /| | / /|_/ /                                                                          "
  print_color "yellow" " / ____/ ___ |/ / _, _/ ___ |/ /  / /                                                                           "
  print_color "yellow" "/_/   /_/  |_/_/_/ |_/_/  |_/_/  /_/                                                                            "
  echo
  print_color "cyan" "__  __                    ____                                   __     ______      __                          "
  print_color "cyan" "\ \/ ____  __  _______   / __ \____ ___  ______ ___  ___  ____  / /_   / ________ _/ /____ _      ______ ___  __"
  print_color "cyan" " \  / __ \/ / / / ___/  / /_/ / __ \`/ / / / __ \`__ \/ _ \/ __ \/ __/  / / __/ __ \`/ __/ _ | | /| / / __ \`/ / / /"
  print_color "cyan" " / / /_/ / /_/ / /     / ____/ /_/ / /_/ / / / / / /  __/ / / / /_   / /_/ / /_/ / /_/  __| |/ |/ / /_/ / /_/ / "
  print_color "cyan" "/_/\____/\__,_/_/     /_/    \__,_/\__, /_/ /_/ /_/\___/_/ /_/\__/   \____/\__,_/\__/\___/|__/|__/\__,_/\__, /  "
  print_color "cyan" "                                  /____/                                                               /____/   "
  echo
  print_color "green" "💰 ═════════════════════════════════════════════════════════════════════════════════════════════════ 💰"
  echo
  print_color "magenta" "                           🎊 Setup Successfully Completed! 🎊"
  print_color "green" "                      🚀 Your crypto payment gateway is ready! 🚀"
  echo
  print_color "green" "₿ 🔥 💎 ⚡ 🌟 💸 🪙 🚀 💰 ₿ 🔥 💎 ⚡ 🌟 💸 🪙 🚀 💰 ₿ 🔥 💎 ⚡ 🌟 💸 🪙 🚀 💰 ₿"
  echo
}

# Interactive menu for no-arguments mode
show_interactive_menu() {
  # Display welcome banner
  display_welcome_banner
  
  echo
  print_color "blue" "╔═══════════════════════════════════════════════════════════╗"
  print_color "blue" "║                    🚀 PayRam Operations Menu              ║"
  print_color "blue" "╚═══════════════════════════════════════════════════════════╝"
  echo
  
  print_color "green" "Please select an operation:"
  echo
  print_color "yellow" "1) 🆕 Install PayRam"
  print_color "gray" "   • Fresh installation with interactive setup"
  print_color "gray" "   • Configure database, SSL, and hot wallet encryption"
  print_color "gray" "   • Deploy new PayRam container"
  echo
  
  print_color "yellow" "2) 🔄 Update PayRam to latest version"
  print_color "gray" "   • Update existing PayRam installation"
  print_color "gray" "   • Preserve configuration and data"
  print_color "gray" "   • Pull latest Docker image and restart"
  echo

  print_color "yellow" "3) 🔄 Restart PayRam container"
  print_color "gray" "   • Restart existing PayRam container"
  print_color "gray" "   • Quick restart without updates"
  print_color "gray" "   • Useful for configuration changes"
  echo

  print_color "yellow" "4) 🗑️  Reset PayRam environment"
  print_color "gray" "   • Completely remove PayRam installation"
  print_color "gray" "   • Delete containers, data, and configuration"
  print_color "gray" "   • ⚠️  WARNING: This will delete ALL PayRam data!"
  echo

  # SSL update option is only relevant on Linux — macOS runs HTTP-only for testing
  local max_choice=5
  if [[ "$(uname -s)" != "Darwin" ]]; then
    print_color "yellow" "5) 🔒 Update SSL Configuration"
    print_color "gray" "   • Add, change, or remove SSL certificate"
    print_color "gray" "   • Switch between Let's Encrypt and custom certs"
    print_color "gray" "   • Change domain name"
    echo
    print_color "yellow" "6) ❌ Exit"
    max_choice=6
  else
    print_color "yellow" "5) ❌ Exit"
  fi
  echo

  while true; do
    read -e -p "Enter your choice (1-$max_choice): " choice
    case $choice in
      1)
        log "INFO" "User selected: Install PayRam"
        MENU_CHOICE=1
        return 0
        ;;
      2)
        log "INFO" "User selected: Update PayRam"
        MENU_CHOICE=2
        return 0
        ;;
      3)
        log "INFO" "User selected: Restart PayRam"
        MENU_CHOICE=3
        return 0
        ;;
      4)
        log "INFO" "User selected: Reset PayRam"
        MENU_CHOICE=4
        return 0
        ;;
      5)
        if [[ "$(uname -s)" != "Darwin" ]]; then
          log "INFO" "User selected: Update SSL Configuration"
          MENU_CHOICE=5
          return 0
        else
          log "INFO" "User selected: Exit"
          print_color "blue" "👋 Goodbye! Thank you for using PayRam setup script."
          exit 0
        fi
        ;;
      6)
        if [[ "$(uname -s)" != "Darwin" ]]; then
          log "INFO" "User selected: Exit"
          print_color "blue" "👋 Goodbye! Thank you for using PayRam setup script."
          exit 0
        else
          print_color "red" "❌ Invalid option. Please select 1-$max_choice."
        fi
        ;;
      *)
        print_color "red" "❌ Invalid option. Please select 1-$max_choice."
        ;;
    esac
  done
}

# Show network selection submenu for install
show_network_selection() {
  echo
  print_color "blue" "╔═══════════════════════════════════════════════════════════╗"
  print_color "blue" "║                    🌐 Network Selection                   ║"
  print_color "blue" "╚═══════════════════════════════════════════════════════════╝"
  echo
  
  print_color "yellow" "Please select the network for PayRam installation:"
  echo
  
  print_color "green" "1) 🌐 Mainnet (Production)"
  print_color "gray" "   • Live Bitcoin, Ethereum, and other cryptocurrencies"
  print_color "gray" "   • Real transactions and payments"
  print_color "gray" "   • Production environment"
  echo
  
  print_color "cyan" "2) 🧪 Testnet (Development) – Best for first-time users, testing out features"
  print_color "gray" "   • Test networks for development and testing"
  print_color "gray" "   • Uses testnet tokens (no monetary value)"
  print_color "gray" "   • Development environment"
  echo
  
  while true; do
    read -e -p "Enter your choice (1-2): " choice
    case $choice in
      1)
        log "INFO" "User selected: Mainnet installation"
        NETWORK_TYPE="mainnet"
        SERVER="PRODUCTION"
        NETWORK_CHOICE=1
        return 0
        ;;
      2)
        log "INFO" "User selected: Testnet installation"
        NETWORK_TYPE="testnet"
        SERVER="DEVELOPMENT"
        NETWORK_CHOICE=2
        return 0
        ;;
      *)
        print_color "red" "❌ Invalid option. Please select 1 or 2."
        ;;
    esac
  done
}

# Restart PayRam container
restart_payram_container() {
  log "INFO" "Starting PayRam container restart..."
  wait_for_certificate_renewal
  
  # Check if PayRam container exists
  if ! docker ps -a --filter "name=^payram$" --format "{{.Names}}" | grep -q "^payram$"; then
    print_color "red" "❌ No PayRam container found."
    print_color "yellow" "Please install PayRam first using option 1."
    return 1
  fi
  
  # Check current container status
  if docker ps --filter "name=^payram$" --filter "status=running" --format "{{.Names}}" | grep -q "^payram$"; then
    print_color "blue" "🔄 Restarting PayRam container..."
    docker restart payram
  else
    print_color "blue" "🚀 Starting stopped PayRam container..."
    docker start payram
  fi
  
  # Verify restart was successful
  sleep 3
  if docker ps --filter "name=^payram$" --filter "status=running" --format "{{.Names}}" | grep -q "^payram$"; then
    print_color "green" "✅ PayRam container is now running!"
    docker ps --filter name=payram
  else
    print_color "red" "❌ Failed to start PayRam container"
    print_color "yellow" "Check logs: docker logs payram"
    return 1
  fi
}

# --- MAIN ORCHESTRATION ---

# Usage information
usage() {
  cat << EOF
PayRam Universal Setup Script v3

USAGE:
    $0 [OPTIONS]

DESCRIPTION:
    Universal setup script for PayRam crypto payment gateway.
    Supports multiple operating systems and provides interactive configuration.

OPTIONS:
    --update --tag=<version> Update existing PayRam installation to specific version
    --restart                Restart PayRam container
    --reset                  Completely remove PayRam (requires confirmation)
    --testnet               Set up testnet environment (DEVELOPMENT mode, recommended for first-time setup)
    --mainnet               Set up mainnet environment (PRODUCTION mode, use with caution!)
    --tag=<tag>             Specify Docker image tag (required with --update)
    --show-setup-key        Show the sign-up link for the first account again
    --new-setup-key         Make a new sign-up link when the setup key is lost (only while the
                            first account does not exist; PayRam restarts)
    --debug                 Enable debug logging
    --unattended            With --mainnet or --testnet: install without questions, on HTTP port 80,
                            with the built-in database, or with the external one in POSTGRES_HOST,
                            POSTGRES_PORT, POSTGRES_DATABASE, POSTGRES_USERNAME and POSTGRES_PASSWORD.
                            With --update: like --yes, and go on when a check only warns.
                            Plain sudo drops POSTGRES_*; set and export them, then run it with
                            sudo --preserve-env=POSTGRES_HOST,POSTGRES_PORT,... (only names, so the
                            password is not in the process list)
    -y, --yes               Answer the optional questions with their default (yes), e.g. removing
                            the old key file ~/.payraminfo/aes/<key> after a v3.14 update. With
                            --update it goes to the target version without asking.
    --database-backed-up    With --update and an external database: you made your own database
                            backup, so do not make one here
    -h, --help              Show this help message

OPTIONAL CONTAINER SETTINGS (environment; saved in config.env and kept on updates):
    PAYRAM_API_LISTEN                      Bind host of the API (default 127.0.0.1; 0.0.0.0 restores
                                           the pre-v3.14 all-interfaces behaviour)
    PAYRAM_ALLOW_PRIVATE_WEBHOOK_TARGETS   Allow webhooks to private addresses
    PAYRAM_GEO_LOOKUP_URL                  IP lookup service URL

    Plain sudo drops these; pass them through env, for example:
      sudo env PAYRAM_API_LISTEN=0.0.0.0 bash -c 'bash <(curl -fsSL $PAYRAM_REMOTE_URL) --update'

AUTOMATIC UPDATES:
    A new install asks whether new releases may install by themselves. PAYRAM_AUTO_UPDATE=yes or
    no answers it; with --unattended they stay off unless it is yes. An update never changes the
    setting. Later: sudo payram-updater auto-update on|off|status, or from v3.15 Settings in the dashboard

THE FIRST ACCOUNT:
    A new install (PayRam 3.14 or later) ends with your own sign-up link. It holds a setup key,
    so nobody else can create the first account. When the output goes to a file or another
    program, the link is not printed; --show-setup-key shows it. To keep the key off the server,
    make it yourself (pr_setup_ and 43 random characters) and pass only its SHA-256, as
    PAYRAM_SETUP_KEY_HASH.

THE INSTALL KEY:
    The key that decrypts your hot wallet keys is stored in the keys folder,
    ~/.payram-core/keys/install.key (mode 0400). It is not in the container's
    environment. Back up the whole keys folder together with the database:
    without the key, the hot wallet cannot be recovered.
      sudo tar -czf payram-keys-backup.tar.gz -C ~/.payram-core keys
    Installs from before v3.14 are migrated on the next --update; no new
    ~/.payraminfo/aes/<key> files are created.


UPDATES:
    --update copies PayRam's data to ~/.payram-backups before it changes anything (an external
    database is exported there instead). PayRam is offline while its data is copied. If the new
    version does not start, the version you had is put back with its data. The backup of the
    last update is kept; it holds your keys, so keep it private.

REMOTE COMMANDS:

  First run without sudo:
    $(build_remote_command nosudo)

  If you see a permissions error, rerun with:
    $(build_remote_command sudo)
    $(build_remote_command sudo --help)
    $(build_remote_command sudo --testnet)
    $(build_remote_command sudo --mainnet)
    $(build_remote_command sudo --update)
    $(build_remote_command sudo --update --tag=v1.5.0)
    $(build_remote_command sudo --reset)
    
    

SUPPORTED SYSTEMS:
    • Ubuntu, Debian, Linux Mint
    • CentOS, RHEL, Rocky Linux, AlmaLinux
    • Fedora
    • Arch Linux
    • Alpine Linux
    

For more information, visit: https://github.com/PayRam/payram-scripts
EOF
}

# Initialize logging with proper error handling
init_logging() {
  local log_header="PayRam Setup Script v3 - $(date)"

  # Try to create log file, fallback if permission denied
  if ! printf '%s\n' "$log_header" | tee "$LOG_FILE" >/dev/null 2>&1; then
    # Fallback to user's home directory if /tmp is not writable
    LOG_FILE="$HOME/payram-setup.log"
    if ! printf '%s\n' "$log_header" | tee "$LOG_FILE" >/dev/null 2>&1; then
      # Final fallback: disable file logging
      LOG_FILE="/dev/null"
      echo "Warning: Could not create log file, logging to console only" >&2
    fi
  fi
}

# Check for existing PayRam installation
check_existing_installation() {
  log "INFO" "Checking for existing PayRam installation..."
  
  local container_running=false
  local container_exists=false
  local config_exists=false
  local data_exists=false
  local installation_found=false
  
  # Initialize directories for checking
  get_payram_directories

  if is_older_droplet; then
    log "WARN" "PayRam is already installed on this droplet. To update it, run: $(build_remote_command sudo --update)"
    exit 0
  fi
  
  # Check for running container (only if docker is available)
  if command -v docker >/dev/null 2>&1 && \
     docker ps --filter "name=^payram$" --filter "status=running" --format "{{.Names}}" 2>/dev/null | grep -q "^payram$"; then
    container_running=true
    installation_found=true
  fi
  
  # Check for existing container (stopped)
  if docker ps -a --filter "name=^payram$" --format "{{.Names}}" 2>/dev/null | grep -q "^payram$"; then
    container_exists=true
    installation_found=true
  fi
  
  # Check for configuration files
  if [[ -f "$PAYRAM_INFO_DIR/config.env" ]] || [[ -d "$PAYRAM_INFO_DIR" ]]; then
    config_exists=true
    installation_found=true
  fi
  
  # Check for data directories
  # Not for the keys folder, an empty log folder or the database's CA certificate
  # alone: those are there before PayRam first ran (an install that was ended, or
  # a certificate copied there first, as the README says).
  if [[ -n "$(find "$PAYRAM_CORE_DIR" -mindepth 1 -maxdepth 1 ! -name keys ! -name tls ! \( -name log -empty \) 2>/dev/null)" ]]; then
    data_exists=true
    installation_found=true
  fi
  
  # If no installation found, proceed normally
  if [[ "$installation_found" == false ]]; then
    log "INFO" "No existing PayRam installation detected. Proceeding with fresh setup..."
    return 0
  fi
  
  # Show detailed warning about existing installation
  echo
  print_color "red" "⚠️  EXISTING PAYRAM INSTALLATION DETECTED!"
  echo
  print_color "yellow" "🔍 Installation Status:"
  
  if [[ "$container_running" == true ]]; then
    print_color "green" "  • PayRam Container: ✅ RUNNING"
    local container_uptime=$(docker ps --filter "name=^payram$" --format "{{.Status}}" 2>/dev/null)
    print_color "gray" "    └─ Status: $container_uptime"
  elif [[ "$container_exists" == true ]]; then
    print_color "yellow" "  • PayRam Container: ⚠️  EXISTS (stopped)"
    local container_status=$(docker ps -a --filter "name=^payram$" --format "{{.Status}}" 2>/dev/null)
    print_color "gray" "    └─ Status: $container_status"
  else
    print_color "gray" "  • PayRam Container: ❌ Not found"
  fi
  
  if [[ "$config_exists" == true ]]; then
    print_color "green" "  • Configuration: ✅ EXISTS"
    print_color "gray" "    └─ Location: $PAYRAM_INFO_DIR"
    if [[ -f "$PAYRAM_INFO_DIR/config.env" ]]; then
      local config_size=$(du -sh "$PAYRAM_INFO_DIR" 2>/dev/null | cut -f1)
      print_color "gray" "    └─ Size: $config_size"
    fi
  else
    print_color "gray" "  • Configuration: ❌ Not found"
  fi
  
  if [[ "$data_exists" == true ]]; then
    print_color "green" "  • Data Directory: ✅ EXISTS"
    print_color "gray" "    └─ Location: $PAYRAM_CORE_DIR"
    local data_size=$(du -sh "$PAYRAM_CORE_DIR" 2>/dev/null | cut -f1)
    print_color "gray" "    └─ Size: $data_size"
  else
    print_color "gray" "  • Data Directory: ❌ Not found"
  fi
  
  echo
  print_color "red" "🚨 CRITICAL WARNING:"
  print_color "yellow" "  • Running setup again may cause data loss or conflicts"
  print_color "yellow" "  • Existing configuration may be overwritten"
  print_color "yellow" "  • Hot wallet keys could become inaccessible"
  print_color "yellow" "  • Database data might be lost or corrupted"
  echo
  
  if [[ "$container_running" == true ]]; then
    # Before --reset and --update: an install that was cut off never showed its link.
    # An existing first account says nothing; no answer, only while a setup key is
    # saved. In a subshell, because config.env (for SSL_CERT_PATH) must not change
    # this run's settings.
    local first_account link_words=""
    first_account="$(source "$PAYRAM_INFO_DIR/config.env" 2>/dev/null || true; check_first_account; printf '%s' "$FIRST_ACCOUNT")" || first_account=unknown
    if [[ "$first_account" == locked || "$first_account" == open ]]; then
      link_words="PayRam is installed, but nobody has an account yet. To get your sign-up link, run:"
      # Another user's home has no config.env, and --show-setup-key works only from that one.
      [[ -f "$PAYRAM_INFO_DIR/config.env" ]] || link_words="PayRam is installed, but nobody has an account yet. To get your sign-up link, run this as the user who installed PayRam:"
    elif [[ "$first_account" == unknown && -e "$PAYRAM_INFO_DIR/$SETUP_KEY_FILE_NAME" ]]; then
      link_words="PayRam is still starting. If you have no account yet, get your sign-up link in a few minutes with:"
    fi
    if [[ -n "$link_words" ]]; then
      print_color "green" "🔑 $link_words"
      print_color "gray" "     $(build_remote_command sudo --show-setup-key)"
      echo
    fi
    print_color "red" "🔥 PayRam is currently RUNNING!"
    print_color "yellow" "   • To deploy a new instance, first reset the environment:"
    print_color "gray" "     sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --reset'"
    print_color "yellow" "   • To keep data and upgrade, use update:"
    print_color "gray" "     sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'"
    echo
    exit 0
  else
    print_color "blue" "💡 Recommended Actions:"
    print_color "gray" "   • Use --update flag to restart/update installation:"
    print_color "gray" "     $(build_remote_command sudo --update)"
    print_color "gray" "   • Use --reset flag to completely remove existing installation:"
    print_color "gray" "     $(build_remote_command sudo --reset)"
    print_color "gray" "   • Manual container restart: docker start payram"
    echo
  fi
  
  print_color "yellow" "💾 Before Continuing - Backup Commands:"
  print_color "gray" "  # Complete backup (RECOMMENDED)"
  print_color "gray" "  tar -czf payram-backup-$(date +%Y%m%d-%H%M%S).tar.gz \\"
  print_color "gray" "      ~/.payraminfo ~/.payram-core 2>/dev/null"
  print_color "gray" "  "
  if [[ "$container_running" == true ]]; then
    print_color "gray" "  # Database backup (while running)"
    print_database_backup_hint "payram-db-backup-$(date +%Y%m%d-%H%M%S).sql"
  elif [[ "$container_exists" == true ]]; then
    print_color "gray" "  # Start container temporarily for backup"
    print_database_backup_hint backup.sql stopped
  fi
  echo
  
  print_color "blue" "📋 What you can do instead:"
  print_color "gray" "  • Update existing installation: sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --update'"
  print_color "gray" "  • Reset environment to start fresh: sudo bash -c 'bash <(curl -fsSL https://payram.com/setup_payram.sh) --reset'"
  print_color "gray" "  • Check current status: docker ps | grep payram"
  print_color "gray" "  • View logs: docker logs payram"
  if [[ "$container_exists" == true && "$container_running" == false ]]; then
    print_color "gray" "  • Start existing container: docker start payram"
  fi
  echo
  if [[ "$UNATTENDED" == true ]]; then exit 1; fi   # nobody reads this: PayRam does not run
  exit 0
}

# Main execution flow
main() {
  # Initialize logging safely
  init_logging
  
  # Check privileges early - all operations except help require root
  if [[ $# -eq 0 || ($# -eq 1 && "$1" != "-h" && "$1" != "--help") || ($# -gt 1) ]]; then
    check_privileges "$@"
  fi
  
  # Parse command line arguments
  local update_mode=false
  local reset_mode=false
  local testnet_mode=false
  local mainnet_mode=false
  local restart_mode=false
  local setup_key_mode=""
  local args_processed=$#
  NEW_IMAGE_TAG=""
  
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        exit 0
        ;;
      --update)
        update_mode=true
        shift
        ;;
      --reset)
        reset_mode=true
        shift
        ;;
      --restart)
        restart_mode=true
        shift
        ;;
      --show-setup-key)
        setup_key_mode=show
        shift
        ;;
      --new-setup-key)
        setup_key_mode=new
        shift
        ;;
      --testnet)
        testnet_mode=true
        NETWORK_TYPE="testnet"
        SERVER="DEVELOPMENT"
        shift
        ;;
      --mainnet)
        mainnet_mode=true
        NETWORK_TYPE="mainnet"
        SERVER="PRODUCTION"
        shift
        ;;
      --tag=*)
        NEW_IMAGE_TAG="${1#*=}"
        shift
        ;;
      --debug)
        DEBUG=1
        shift
        ;;
      --unattended)
        UNATTENDED=true
        ASSUME_YES=true
        shift
        ;;
      -y|--yes)
        ASSUME_YES=true
        shift
        ;;
      --database-backed-up)
        DATABASE_BACKED_UP=true
        shift
        ;;
      *)
        log "ERROR" "Unknown option: $1"
        usage
        exit 1
        ;;
    esac
  done
  
  if [[ "$UNATTENDED" == true && "$testnet_mode" != true && "$mainnet_mode" != true && "$update_mode" != true ]]; then
    log "ERROR" "--unattended needs --mainnet, --testnet or --update"
    exit 1
  fi

  # If no arguments were provided, show interactive menu
  if [[ $args_processed -eq 0 ]]; then
    show_interactive_menu
    
    case $MENU_CHOICE in
      1)
        show_network_selection
        ;;
      2) update_mode=true ;;
      3) restart_mode=true ;;
      4) reset_mode=true ;;
      5)
        configure_ssl_update
        exit 0
        ;;
    esac
  fi
  
  
  # Handle special modes
  if [[ -n "$setup_key_mode" ]]; then
    "${setup_key_mode}_setup_key" || exit 1
    exit 0
  fi

  if [[ "$reset_mode" == true ]]; then
    reset_payram_environment
    exit 0
  fi
  
  if [[ "$update_mode" == true ]]; then
    update_payram_container
    report_setup_key || true
    exit 0
  fi
  
  if [[ "$restart_mode" == true ]]; then
    restart_payram_container
    exit 0
  fi

  # Fresh installation workflow
  log "SUCCESS" "Starting PayRam setup..."
  
  # Step 1: System detection FIRST — OS_FAMILY must be set before the
  # install-time port prompt (configure_port_mapping) checks availability.
  detect_system_info

  # Check for existing installation before proceeding
  check_existing_installation

  # Step 2: Install dependencies
  install_all_dependencies
  
  # Step 3: Setup directories and defaults
  get_payram_directories
  set_configuration_defaults

  # Optional container settings from this run's environment: refuse a bad
  # value now, before anything is installed.
  if ! resolve_passthrough_env; then
    exit 1
  fi
  
  # Apply testnet mode if selected
  if [[ "$testnet_mode" == true ]]; then
    log "INFO" "Testnet mode enabled"
    NETWORK_TYPE="testnet"
    SERVER="DEVELOPMENT"
  fi
  
  # Apply mainnet mode if selected
  if [[ "$mainnet_mode" == true ]]; then
    log "INFO" "Mainnet mode enabled"
    NETWORK_TYPE="mainnet"
    SERVER="PRODUCTION"
  fi
  
  # Apply network selection from interactive menu
  if [[ "$NETWORK_CHOICE" == "2" ]]; then
    log "INFO" "Applying testnet configuration from menu selection"
    NETWORK_TYPE="testnet"
    SERVER="DEVELOPMENT"
  elif [[ "$NETWORK_CHOICE" == "1" ]]; then
    log "INFO" "Applying mainnet configuration from menu selection"
    NETWORK_TYPE="mainnet"
    SERVER="PRODUCTION"
  fi
  
  # Set image tag
  IMAGE_TAG="${NEW_IMAGE_TAG:-$DEFAULT_IMAGE_TAG}"
  
  # Step 4: Interactive configuration
  log "INFO" "Starting interactive configuration..."
  echo
  print_color "blue" "=== PayRam Configuration ==="
  echo
  
  configure_database
  configure_ssl
  configure_port_mapping
  ask_auto_update

  # Step 5: Generate hot wallet encryption key
  show_progress 9 10 "Setting up hot wallet encryption (AES-256)"
  generate_aes_key || return 1
  
  # Step 6: Configuration summary
  echo
  print_color "blue" "=== Configuration Summary ==="
  log "INFO" "Docker Image: payramapp/payram:$IMAGE_TAG"
  log "INFO" "Network Mode: $NETWORK_TYPE"
  log "INFO" "Server Mode: $SERVER"
  log "INFO" "Database: $DB_HOST:$DB_PORT/$DB_NAME"
  database_is_bundled || log "INFO" "Database TLS: ${POSTGRES_SSLMODE:-disable}"
  warn_database_tls
  log "INFO" "SSL Path: ${SSL_CERT_PATH:-Not configured}"
  log "INFO" "Port Mapping: ${PRIMARY_PORT_MAPPING:-80:80}"
  log "INFO" "Automatic updates: $AUTO_UPDATE"
  echo
  
  print_color "yellow" "🔐 Security Architecture:"
  print_color "gray" "  • Hot wallet encryption: AES-256 (for withdrawal operations only)"
  print_color "gray" "  • Cold wallets: Keys never stored on server"
  print_color "gray" "  • Deposit wallets: Smart sweep technology, no keys stored"
  print_color "gray" "  • Database: Transaction history + encrypted hot wallet keys"
  echo
  
  print_color "blue" "💾 Persistent Storage:"
  print_color "gray" "  • Configuration: $PAYRAM_INFO_DIR"
  print_color "gray" "  • Install key (keys folder): $PAYRAM_CORE_DIR/keys"
  print_color "gray" "  • Application data: $PAYRAM_CORE_DIR"
  print_color "gray" "  • Required space: 5GB minimum, 10GB recommended"
  print_color "gray" "  • Backup critical: the keys folder + database data"
  echo
  
  if [[ "$UNATTENDED" != true ]]; then
    read -e -p "Press [Enter] to deploy PayRam container..."
  fi
  
  # Step 7: Deploy container
  if deploy_payram_container; then
    display_success_banner
    
    log "SUCCESS" "PayRam installation completed successfully! 🎉"
    
    # Not while the first start still sets up the database: the test pauses PayRam.
    if [[ "${SSL_MODE:-}" == "letsencrypt" ]] && wait_until_payram_answers "$HEALTH_WAIT_MINUTES"; then
      check_certificate_renewal "$DOMAIN_NAME"
    fi

    # Display access URLs with both local and public options
    display_access_urls

    # Install the updater service. Without it dashboard updates do not work,
    # so a failure ends the run non-zero, after the notices below.
    local updater_installed=true
    install_payram_updater || updater_installed=false
    sync_updater_database_ca
    if [[ "$updater_installed" == true ]]; then apply_auto_update; fi

    # Show firewall notice with AI prompt
    display_firewall_notice

    if [[ "$updater_installed" != true ]]; then
      log "ERROR" "PayRam is running, but the PayRam Updater is not installed. Install it with the command above; until then, updates from the dashboard do not work."
    fi

    # Last, so it is what the person sees.
    report_setup_key new-install || true
    [[ "$updater_installed" == true ]] || exit 1
  else
    log "ERROR" "PayRam setup failed"
    log "INFO" "Check logs at: $LOG_FILE"
    log "INFO" "For support, visit: https://github.com/PayRam/payram-scripts/issues"
    exit 1
  fi
}

# Execute main function with all arguments
main "$@"


