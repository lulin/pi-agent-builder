#!/usr/bin/env bash
# native-setup.sh - minimal native Pi environment used by setup.sh --mode native.
# Installs only Node.js (when needed), Pi, pi-web-ui, and the build tools
# pi-web-ui needs. It deliberately does not manage uv, Rust, Go, or other
# personal toolchains.
set -euo pipefail

PI_WEB_UI_VERSION="${PI_WEB_UI_VERSION:-0.122.0}"
UPGRADE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --upgrade) UPGRADE=1; shift ;;
    -h|--help)
      cat <<'USAGE'
Usage: scripts/native-setup.sh [--upgrade]

Installs Node.js (if needed), Pi, pi-web-ui and its build tools for native
WSL/VM use. Does not install uv, Rust, Go, or Podman.
USAGE
      exit 0
      ;;
    *) echo "native-setup: unknown option: $1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*" >&2; }
die() { say "native-setup: $*"; exit 1; }

linux_cmd_path() {
  local name="$1" p
  for p in "$HOME/.local/bin/$name" "/usr/local/bin/$name" "/usr/bin/$name" "/bin/$name"; do
    if [ -x "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  p="$(command -v "$name" 2>/dev/null || true)"
  case "$p" in
    ""|/mnt/*) return 1 ;;
  esac
  printf '%s\n' "$p"
}

linux_tool() {
  linux_cmd_path "$1" >/dev/null 2>&1
}

node_ok() {
  local node_bin
  node_bin="$(linux_cmd_path node)" || return 1
  "$node_bin" -e 'const v=process.versions.node.split(".").map(Number); process.exit(v[0] > 22 || (v[0] === 22 && v[1] >= 19) ? 0 : 1)' >/dev/null 2>&1
}

sudo_run() {
  command -v sudo >/dev/null 2>&1 || die "sudo is required to install system packages"
  sudo "$@"
}

fetch_url() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- "$1"
  else
    die "curl or wget is required"
  fi
}

ensure_node() {
  if node_ok && linux_tool npm; then
    say "node $("$(linux_cmd_path node)" --version) is already installed"
    return 0
  fi

  say "Installing Node.js 24 ..."
  if command -v apt-get >/dev/null 2>&1; then
    fetch_url https://deb.nodesource.com/setup_24.x | sudo_run bash -
    sudo_run env DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
  elif command -v zypper >/dev/null 2>&1; then
    if ! sudo_run zypper --non-interactive install nodejs24; then
      sudo_run zypper --non-interactive install nodejs-default
    fi
    if ! linux_tool npm; then
      if ! sudo_run zypper --non-interactive install npm24; then
        sudo_run zypper --non-interactive install npm-default
      fi
    fi
  elif command -v dnf >/dev/null 2>&1; then
    sudo_run dnf install -y nodejs npm
  elif command -v pacman >/dev/null 2>&1; then
    sudo_run pacman -S --needed --noconfirm nodejs npm
  elif command -v apk >/dev/null 2>&1; then
    sudo_run apk add nodejs npm
  else
    die "no supported package manager found for Node.js"
  fi

  hash -r
  node_ok || die "Node.js is still older than 22.19"
  linux_tool npm || die "npm not found after installing Node.js"
  say "node $("$(linux_cmd_path node)" --version) installed"
}

pi_linux_path() {
  linux_cmd_path pi >/dev/null 2>&1
}

ensure_pi() {
  if pi_linux_path; then
    local pi_bin
    pi_bin="$(linux_cmd_path pi)"
    if [ "$UPGRADE" = 1 ]; then
      say "Updating Pi ..."
      "$pi_bin" update
    else
      say "pi $("$pi_bin" --version 2>/dev/null | head -n1) is already installed"
    fi
    return 0
  fi

  node_ok || die "Node.js >= 22.19 is required before installing Pi"
  say "Installing Pi ..."
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/pi-install.XXXXXX")"
  curl -fsSL https://pi.dev/install.sh -o "$tmp"
  if command -v setsid >/dev/null 2>&1; then
    setsid --wait sh "$tmp"
  else
    sh "$tmp"
  fi
  rm -f "$tmp"
  export PATH="$HOME/.local/bin:$PATH"
  pi_linux_path || die "Pi installation did not produce a Linux pi command"
}

ensure_build_tools() {
  linux_tool make || need_build_tools=1
  linux_tool g++ || need_build_tools=1
  linux_tool python3 || need_build_tools=1
  [ "${need_build_tools:-0}" = 1 ] || return 0
  say "Installing build tools needed by pi-web-ui (node-pty) ..."
  if command -v apt-get >/dev/null 2>&1; then
    sudo_run env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    sudo_run env DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential python3
  elif command -v zypper >/dev/null 2>&1; then
    sudo_run zypper --non-interactive install gcc gcc-c++ make python3
  elif command -v dnf >/dev/null 2>&1; then
    sudo_run dnf install -y gcc gcc-c++ make python3
  elif command -v pacman >/dev/null 2>&1; then
    sudo_run pacman -S --needed --noconfirm base-devel python
  elif command -v apk >/dev/null 2>&1; then
    sudo_run apk add --no-cache build-base python3
  else
    die "cannot install build tools: no supported package manager"
  fi
}

ensure_pi_web_ui() {
  if linux_tool pi-web-ui && [ "$UPGRADE" != 1 ]; then
    say "pi-web-ui $("$(linux_cmd_path pi-web-ui)" --version 2>/dev/null | head -n1) is already installed"
    return 0
  fi
  local npm_bin
  npm_bin="$(linux_cmd_path npm)" || die "npm not found"
  ensure_build_tools
  local package="pi-web-ui@$PI_WEB_UI_VERSION"
  if [ "$UPGRADE" = 1 ]; then
    package="pi-web-ui@latest"
  fi
  say "Installing $package ..."
  "$npm_bin" install --global --prefix "$HOME/.local" \
    --allow-scripts=node-pty,@google/genai,protobufjs \
    "$package"
  hash -r
  linux_tool pi-web-ui || die "pi-web-ui installation failed"
}

ensure_node
ensure_pi
ensure_pi_web_ui

say ""
say "Native tools are ready:"
say "  pi         $(linux_cmd_path pi)"
say "  pi-web-ui  $(linux_cmd_path pi-web-ui)"
say "  node       $("$(linux_cmd_path node)" --version)"
