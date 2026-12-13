#!/usr/bin/env bash
# bootstrap.sh - set up Pi and common development tools on a Linux host or WSL.
#
# Run it as your normal user (not root). It uses sudo only for system packages.
set -euo pipefail

WITH_PODMAN=0
WITH_WEB_UI=0
WITH_RUST=1
WITH_GO=1
WITH_NODE=1
UPDATE_PI=0
DRY_RUN=0
TARGET_ENV=auto

if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
else
  C_RESET=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
fi

say() { printf '%s\n' "$*" >&2; }
info() { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET" >&2; }
warn() { printf '%s%s%s\n' "$C_YELLOW" "$*" "$C_RESET" >&2; }
die() { printf '%s%s:%s %s\n' "$C_RED" "bootstrap" "$C_RESET" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
bootstrap.sh - install Pi and common tools on Linux / WSL

Usage:
  ./bootstrap.sh [options]

Options:
  --native          Host tools only; never install/use Podman
  --env KIND        Override detection: auto | native | wsl | vm
  --with-podman     Install Podman (for the Linux desktop container setup)
  --with-web-ui     Install the pi-web-ui npm package on the host
  --no-rust         Skip Rust
  --no-go           Skip Go
  --no-node         Do not install Node.js (Pi still needs Node >= 22.19)
  --update-pi       Run `pi update` when Pi is already installed
  --dry-run         Print actions without executing them
  -h, --help        Show this help

What it installs:
  - base packages: git, curl, ripgrep, jq, build tools, Python 3
  - Node.js 24 (NodeSource on Debian/Ubuntu, distro package elsewhere)
  - uv (official installer, user-local)
  - Rust (rustup, user-local)
  - Go (official tarball, user-local)
  - Pi (official installer, user-local)
  - pi-web-ui (optional, user-local npm prefix)

Everything user-level goes under ~/.local, ~/.cargo, and ~/.rustup.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --with-podman) WITH_PODMAN=1; shift ;;
    --native) TARGET_ENV=native; shift ;;
    --env)
      [ "$#" -ge 2 ] || die "--env needs a value (auto|native|wsl|vm)"
      TARGET_ENV="$2"
      shift 2
      ;;
    --with-web-ui) WITH_WEB_UI=1; shift ;;
    --no-rust) WITH_RUST=0; shift ;;
    --no-go) WITH_GO=0; shift ;;
    --no-node) WITH_NODE=0; shift ;;
    --update-pi) UPDATE_PI=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

case "$TARGET_ENV" in
  auto|native|wsl|vm) ;;
  *) die "unknown --env value '$TARGET_ENV' (expected auto, native, wsl, or vm)" ;;
esac

if [ "$TARGET_ENV" = "native" ] && [ "$WITH_PODMAN" = 1 ]; then
  die "--native and --with-podman are mutually exclusive"
fi

run() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '+'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

sudo_run() {
  run sudo "$@"
}

is_wsl() {
  [ -n "${WSL_DISTRO_NAME:-}" ] && return 0
  grep -qiE '(microsoft|wsl)' /proc/version 2>/dev/null && return 0
  command -v systemd-detect-virt >/dev/null 2>&1 || return 1
  systemd-detect-virt 2>/dev/null | grep -qE '^(wsl|microsoft)$'
}

is_vm() {
  local virt dmi
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    virt="$(systemd-detect-virt --vm 2>/dev/null || true)"
    case "$virt" in
      ""|none) ;;
      *) VM_DETAIL="$virt"; return 0 ;;
    esac
  fi
  dmi="$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | tr '\n' ' ' | tr '[:upper:]' '[:lower:]')"
  case "$dmi" in
    *virtualbox*|*vmware*|*kvm*|*qemu*|*xen*|*bochs*|*parallels*|*hyper-v*|*virtual*)
      VM_DETAIL="dmi"
      return 0
      ;;
  esac
  return 1
}

is_container() {
  [ -f /.dockerenv ] && return 0
  [ -f /run/.containerenv ] && return 0
  command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --container 2>/dev/null | grep -qvE '^(none|)$'
}

detect_environment() {
  ENV_KIND=""
  ENV_DETAIL=""
  if [ "$TARGET_ENV" != auto ]; then
    ENV_KIND="$TARGET_ENV"
    ENV_DETAIL="forced"
    return 0
  fi
  if is_wsl; then
    ENV_KIND=wsl
    ENV_DETAIL="Microsoft WSL"
  elif is_container; then
    ENV_KIND=container
    ENV_DETAIL="container"
  elif is_vm; then
    ENV_KIND=vm
    ENV_DETAIL="${VM_DETAIL:-virtual machine}"
  else
    ENV_KIND=native
    ENV_DETAIL="bare metal"
  fi
}

detect_package_manager() {
  if command -v apt-get >/dev/null 2>&1; then
    PKG=apt
  elif command -v zypper >/dev/null 2>&1; then
    PKG=zypper
  elif command -v dnf >/dev/null 2>&1; then
    PKG=dnf
  elif command -v pacman >/dev/null 2>&1; then
    PKG=pacman
  elif command -v apk >/dev/null 2>&1; then
    PKG=apk
  else
    die "unsupported distribution: no apt, zypper, dnf, pacman, or apk found"
  fi
}

install_packages() {
  case "$PKG" in
    apt)
      sudo_run env DEBIAN_FRONTEND=noninteractive apt-get update -qq
      sudo_run env DEBIAN_FRONTEND=noninteractive \
        apt-get install -y -qq --no-install-recommends "$@"
      ;;
    zypper)
      sudo_run zypper --non-interactive install "$@"
      ;;
    dnf)
      sudo_run dnf install -y "$@"
      ;;
    pacman)
      sudo_run pacman -S --needed --noconfirm "$@"
      ;;
    apk)
      sudo_run apk add --no-cache "$@"
      ;;
    *)
      die "internal error: unknown package manager '$PKG'"
      ;;
  esac
}

base_packages() {
  case "$PKG" in
    apt)
      printf '%s\n' git curl ca-certificates gnupg tar gzip xz-utils unzip jq ripgrep \
        fd-find less procps openssh-client build-essential
      ;;
    zypper)
      printf '%s\n' git curl ca-certificates tar gzip xz unzip jq ripgrep \
        fd less procps openssh-clients gcc gcc-c++ make
      ;;
    dnf)
      printf '%s\n' git curl ca-certificates tar gzip xz unzip jq ripgrep \
        fd-find less procps openssh-clients gcc gcc-c++ make
      ;;
    pacman)
      printf '%s\n' git curl ca-certificates tar gzip xz unzip jq ripgrep \
        fd less procps openssh base-devel
      ;;
    apk)
      printf '%s\n' git curl ca-certificates tar gzip xz unzip jq ripgrep \
        fd less procps openssh-client build-base
      ;;
  esac
}

node_version_ok() {
  local node_path
  node_path="$(command -v node 2>/dev/null || true)"
  case "$node_path" in
    ""|/mnt/[a-zA-Z]/*) return 1 ;;
  esac
  node -e 'const v=process.versions.node.split(".").map(Number); process.exit(v[0] > 22 || (v[0] === 22 && v[1] >= 19) ? 0 : 1)' >/dev/null 2>&1
}

pi_linux_path() {
  local p
  p="$(command -v pi 2>/dev/null || true)"
  case "$p" in
    /mnt/[a-zA-Z]/*) return 1 ;;
  esac
  [ -n "$p" ]
}

ensure_python() {
  if command -v python3 >/dev/null 2>&1; then
    return 0
  fi
  say "Installing Python 3 ..."
  case "$PKG" in
    apt) install_packages python3 ;;
    zypper)
      if ! install_packages python3; then
        local candidate
        for candidate in python314 python313 python312 python311; do
          if install_packages "$candidate"; then
            break
          fi
        done
      fi
      ;;
    dnf) install_packages python3 ;;
    pacman) install_packages python ;;
    apk) install_packages python3 ;;
  esac
  if [ "$DRY_RUN" = 0 ] && ! command -v python3 >/dev/null 2>&1; then
    die "python3 not found after installation"
  fi
}

ensure_fd() {
  if command -v fd >/dev/null 2>&1; then
    return 0
  fi
  if command -v fdfind >/dev/null 2>&1; then
    run mkdir -p "$HOME/.local/bin"
    run ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"
    if [ "$DRY_RUN" = 0 ]; then
      say "Linked fd -> $HOME/.local/bin/fd"
    fi
  elif [ "$DRY_RUN" = 0 ]; then
    warn "fd/fdfind not found after package installation"
  fi
}

ensure_node() {
  if [ "$WITH_NODE" = 0 ]; then
    if ! node_version_ok; then
      warn "Node.js >= 22.19 is required by Pi; skipping Node installation because of --no-node"
    fi
    return 0
  fi
  if node_version_ok && command -v npm >/dev/null 2>&1; then
    say "node $(node --version) is already installed"
    return 0
  fi

  say "Installing Node.js 24 ..."
  case "$PKG" in
    apt)
      run curl -fsSL https://deb.nodesource.com/setup_24.x -o /tmp/nodesource_setup.sh
      sudo_run bash /tmp/nodesource_setup.sh
      run rm -f /tmp/nodesource_setup.sh
      install_packages nodejs
      ;;
    zypper)
      if ! install_packages nodejs24; then
        install_packages nodejs-default
      fi
      ;;
    dnf) install_packages nodejs npm ;;
    pacman) install_packages nodejs npm ;;
    apk) install_packages nodejs npm ;;
  esac
  hash -r
  if ! command -v npm >/dev/null 2>&1; then
    case "$PKG" in
      zypper)
        if ! install_packages npm24; then
          install_packages npm-default
        fi
        ;;
      *) install_packages npm ;;
    esac
  fi

  if [ "$DRY_RUN" = 0 ] && ! node_version_ok; then
    die "Node.js is still older than 22.19; install Node 24 manually and rerun"
  fi
  if [ "$DRY_RUN" = 0 ] && ! command -v npm >/dev/null 2>&1; then
    die "npm not found after installing Node.js; install npm and rerun"
  fi
  if command -v node >/dev/null 2>&1; then
    say "node $(node --version) installed"
  fi
}

ensure_uv() {
  if command -v uv >/dev/null 2>&1; then
    say "uv is already installed ($(uv --version | head -n1))"
    return 0
  fi
  say "Installing uv ..."
  run curl -LsSf https://astral.sh/uv/install.sh -o /tmp/uv-install.sh
  run env UV_INSTALL_DIR="$HOME/.local/bin" INSTALLER_NO_MODIFY_PATH=1 \
    sh /tmp/uv-install.sh
  run rm -f /tmp/uv-install.sh
  export PATH="$HOME/.local/bin:$PATH"
}

ensure_rust() {
  if [ "$WITH_RUST" = 0 ]; then
    return 0
  fi
  if command -v rustc >/dev/null 2>&1; then
    say "$(rustc --version) is already installed"
    return 0
  fi
  say "Installing Rust ..."
  run curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o /tmp/rustup-init.sh
  run sh /tmp/rustup-init.sh -y --no-modify-path
  run rm -f /tmp/rustup-init.sh
  export PATH="$HOME/.cargo/bin:$PATH"
}

ensure_go() {
  if [ "$WITH_GO" = 0 ]; then
    return 0
  fi
  if command -v go >/dev/null 2>&1; then
    say "$(go version) is already installed"
    return 0
  fi
  local arch version url tmp
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) die "unsupported architecture for Go: $(uname -m)" ;;
  esac

  if [ "$DRY_RUN" = 1 ]; then
    run curl -fsSL "https://go.dev/dl/goX.Y.Z.linux-${arch}.tar.gz" -o /tmp/go.tar.gz
    run tar -C "$HOME/.local" -xzf /tmp/go.tar.gz
    return 0
  fi

  say "Installing the latest Go ..."
  version="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n1)"
  [ -n "$version" ] || die "could not determine the latest Go version"
  url="https://go.dev/dl/${version}.linux-${arch}.tar.gz"
  tmp="$(mktemp)"
  mkdir -p "$HOME/.local"
  run curl -fsSL "$url" -o "$tmp"
  run rm -rf "$HOME/.local/go"
  run tar -C "$HOME/.local" -xzf "$tmp"
  run rm -f "$tmp"
  export PATH="$HOME/.local/go/bin:$PATH"
  say "$(go version) installed"
}

ensure_pi() {
  if pi_linux_path; then
    if [ "$UPDATE_PI" = 1 ]; then
      run pi update
    else
      say "pi $(pi --version 2>/dev/null | head -n1) is already installed"
    fi
    return 0
  fi

  if [ "$DRY_RUN" = 0 ] && { ! node_version_ok || ! command -v npm >/dev/null 2>&1; }; then
    die "Pi needs Node.js >= 22.19 and npm; install Node first (remove --no-node)"
  fi

  say "Installing Pi ..."
  run curl -fsSL https://pi.dev/install.sh -o /tmp/pi-install.sh
  if command -v setsid >/dev/null 2>&1; then
    # Run without a controlling terminal so the installer does not prompt.
    run setsid --wait sh /tmp/pi-install.sh
  else
    run sh /tmp/pi-install.sh
  fi
  run rm -f /tmp/pi-install.sh
  export PATH="$HOME/.local/bin:$PATH"
  hash -r

  if [ "$DRY_RUN" = 0 ] && ! pi_linux_path; then
    die "Pi installation did not produce a Linux 'pi' command; check the installer output"
  fi
}

ensure_web_ui() {
  if [ "$WITH_WEB_UI" = 0 ]; then
    return 0
  fi
  if [ "$DRY_RUN" = 0 ]; then
    command -v npm >/dev/null 2>&1 || die "npm not found; install Node first"
  fi
  say "Installing pi-web-ui ..."
  run npm install --global --prefix "$HOME/.local" \
    --allow-scripts=node-pty,@google/genai,protobufjs pi-web-ui@latest
  hash -r
}

ensure_podman() {
  if [ "$WITH_PODMAN" = 0 ]; then
    return 0
  fi
  say "Installing Podman ..."
  case "$PKG" in
    apt) install_packages podman uidmap slirp4netns fuse-overlayfs catatonit ;;
    zypper|dnf|pacman|apk) install_packages podman catatonit ;;
  esac
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  command -v podman >/dev/null 2>&1 || die "Podman installation failed"
  if ! podman info >/dev/null 2>&1; then
    warn "podman is installed but 'podman info' failed for this user."
    warn "Check subuid/subgid mappings and cgroup v2; see docs/troubleshooting.md."
  else
    say "$(podman --version) is ready"
  fi
}

add_path_block() {
  local rc="$1"
  local marker="# >>> pictl bootstrap >>>"
  if [ "$DRY_RUN" = 1 ]; then
    say "+ update PATH block in $rc"
    return 0
  fi
  [ -f "$rc" ] || touch "$rc"
  if grep -Fq "$marker" "$rc"; then
    return 0
  fi
  {
    printf '\n%s\n' "$marker"
    printf 'export PATH="$HOME/.local/bin:$HOME/.pi/agent/bin:$HOME/.cargo/bin:$HOME/.local/go/bin:$PATH"\n'
    printf '# <<< pictl bootstrap <<<\n'
  } >> "$rc"
}

print_summary() {
  printf '\n%sAvailable tools%s\n' "$C_GREEN" "$C_RESET" >&2
  local c
  for c in pi node npm uv rustc cargo go podman fd pi-web-ui; do
    command -v "$c" >/dev/null 2>&1 || continue
    case "$c" in
      go) printf '  %-12s %s\n' "$c" "$(go version 2>/dev/null | awk '{print $3}')" >&2 ;;
      uv) printf '  %-12s %s\n' "$c" "$(uv --version 2>/dev/null | head -n1 | sed 's/^uv //')" >&2 ;;
      fd) printf '  %-12s %s\n' "$c" "$(fd --version 2>/dev/null | head -n1 | sed 's/^fd //')" >&2 ;;
      rustc|cargo) printf '  %-12s %s\n' "$c" "$("$c" --version 2>/dev/null | awk '{print $2}')" >&2 ;;
      *) printf '  %-12s %s\n' "$c" "$("$c" --version 2>/dev/null | head -n1)" >&2 ;;
    esac
  done
}

detect_environment
if [ "$WITH_PODMAN" = 1 ] && [ "$ENV_KIND" != "native" ]; then
  warn "Detected $ENV_KIND; Podman is usually unnecessary here. Continuing because --with-podman was passed."
fi
if [ "$TARGET_ENV" = "auto" ]; then
  say "Detected environment: $ENV_KIND ($ENV_DETAIL)"
else
  say "Environment: $ENV_KIND (forced)"
fi

detect_package_manager

if [ "$(id -u)" -eq 0 ]; then
  die "run as your normal user, not root"
fi
command -v sudo >/dev/null 2>&1 || die "sudo is required to install system packages"

if [ "$DRY_RUN" = 1 ]; then
  say "Dry run: commands will be printed, not executed."
else
  sudo -v
fi

mapfile -t packages < <(base_packages)
install_packages "${packages[@]}"

ensure_python
ensure_fd
ensure_node

export PATH="$HOME/.local/bin:$HOME/.pi/agent/bin:$HOME/.cargo/bin:$HOME/.local/go/bin:$PATH"

ensure_uv
ensure_rust
ensure_go
ensure_pi
ensure_web_ui
ensure_podman

run mkdir -p "$HOME/Agentic" "$HOME/Agentic/PWU"

add_path_block "$HOME/.bashrc"
add_path_block "$HOME/.profile"
if [ -f "$HOME/.zshrc" ] || command -v zsh >/dev/null 2>&1; then
  add_path_block "$HOME/.zshrc"
fi

repo_dir="$(cd -- "$(dirname -- "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
if [ -x "$repo_dir/bin/pictl" ]; then
  run mkdir -p "$HOME/.local/bin"
  if [ ! -e "$HOME/.local/bin/pictl" ] || [ -L "$HOME/.local/bin/pictl" ]; then
    run ln -sf "$repo_dir/bin/pictl" "$HOME/.local/bin/pictl"
    if [ "$DRY_RUN" = 0 ]; then
      say "Linked pictl -> $HOME/.local/bin/pictl"
    fi
  else
    warn "not overwriting existing $HOME/.local/bin/pictl"
  fi
fi

hash -r
print_summary

if [ "$ENV_KIND" = "wsl" ]; then
  say ""
  if [ ! -d /run/systemd/system ]; then
    warn "WSL: systemd is not running. Pi's TUI works now; for background services,"
    warn "add [boot] systemd=true to /etc/wsl.conf, run 'wsl --shutdown', and reopen WSL."
  fi
  say "Pi Web UI started inside WSL should be reachable from Windows at http://localhost:8787."
fi

say ""
info "Next steps"
say "  Open a new shell (or source ~/.bashrc) to pick up the PATH changes."
say "  Host / WSL:  cd /path/to/project && pi"
say "               pi-web-ui --cwd ~/Agentic/PWU --no-browser   (if installed)"
if [ "$WITH_PODMAN" = 1 ]; then
  say "  Linux desktop container:"
  say "     cd $repo_dir"
  say "     ./bin/pictl init"
  say "     ./bin/pictl build       # or set PI_IMAGE to your ACR image and pull"
  say "     ./bin/pictl service install"
else
  say "  Native mode: no Podman, no pictl. Run Pi directly from a project."
fi