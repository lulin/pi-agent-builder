#!/bin/sh
# setup.sh - install pictl and prepare container or native mode.
#
# Run from a clone:
#   ./setup.sh --mode container --image registry.cn-hangzhou.aliyuncs.com/<ns>/pi-agent:latest
#   ./setup.sh --mode native
#
# Or through a pipe:
#   curl -fsSL https://raw.githubusercontent.com/lulin/pi-agent-builder/main/setup.sh \
#     | sh -s -- --mode container --image registry.cn-hangzhou.aliyuncs.com/<ns>/pi-agent:latest
#   curl -fsSL https://raw.githubusercontent.com/lulin/pi-agent-builder/main/setup.sh \
#     | sh -s -- --mode native
set -eu

HOME="${HOME:-}"
PROGRAM="setup.sh"
PICTL_REPO="${PICTL_REPO:-lulin/pi-agent-builder}"
PICTL_REF="${PICTL_REF:-main}"
PICTL_URL="${PICTL_URL:-}"
BIN_DIR="${PICTL_BIN_DIR:-$HOME/.local/bin}"
CONFIG_DIR="${PICTL_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/pictl}"
CONFIG_FILE="${PICTL_CONFIG:-$CONFIG_DIR/config.env}"

OPT_IMAGE=""
OPT_SOURCE_IMAGE=""
OPT_PULL=0
OPT_BUILD=0
OPT_NO_PULL=0
OPT_YES=0
OPT_MIGRATE=0
OPT_MODE=auto
OPT_UPGRADE=0

say() { printf '%s\n' "$*" >&2; }
die() { say "$PROGRAM: $*"; exit 1; }

usage() {
  cat <<'USAGE'
setup.sh - install pictl and prepare container or native mode

Usage:
  ./setup.sh [options]
  curl -fsSL <url>/setup.sh | sh -s -- [options]

Options:
  --image REF           Image reference pictl should use; written to config
  --source-image REF    Pull/tag REF as the expected image (tag mismatch)
  --pull                Pull/refresh the exact image (also when present)
  --build               Build the image locally if missing (requires repo)
  --no-pull             Never pull; print instructions instead
  --mode MODE           auto | container | native (default: auto)
  --upgrade             Native only: upgrade Pi and pi-web-ui
  --yes, -y             Non-interactive; pull a missing image
  --migrate             Migrate legacy config defaults from older setups
  --bin-dir DIR         Install directory (default ~/.local/bin)
  --ref REF             Git ref for curl installs (default main)
  --repo OWNER/REPO     GitHub repo for curl installs
  --pictl-url URL       Full URL to bin/pictl
  -h, --help            Show this help

The script installs pictl to ~/.local/bin, selects container or native mode,
creates ~/.config/pictl if needed, and prepares the selected environment.
Container mode checks PI_IMAGE and offers a pull or local build. Native mode
installs Node.js (if needed), Pi, pi-web-ui and its build tools, but not
Podman/uv/Rust/Go.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --image)
      [ "$#" -ge 2 ] || die "--image needs a value"
      OPT_IMAGE="$2"
      shift 2
      ;;
    --source-image)
      [ "$#" -ge 2 ] || die "--source-image needs a value"
      OPT_SOURCE_IMAGE="$2"
      shift 2
      ;;
    --pull) OPT_PULL=1; shift ;;
    --build) OPT_BUILD=1; shift ;;
    --no-pull) OPT_NO_PULL=1; shift ;;
    --yes|-y) OPT_YES=1; shift ;;
    --migrate) OPT_MIGRATE=1; shift ;;
    --mode)
      [ "$#" -ge 2 ] || die "--mode needs a value (auto|container|native)"
      OPT_MODE="$2"
      shift 2
      ;;
    --upgrade) OPT_UPGRADE=1; shift ;;
    --bin-dir)
      [ "$#" -ge 2 ] || die "--bin-dir needs a value"
      BIN_DIR="$2"
      shift 2
      ;;
    --ref)
      [ "$#" -ge 2 ] || die "--ref needs a value"
      PICTL_REF="$2"
      shift 2
      ;;
    --repo)
      [ "$#" -ge 2 ] || die "--repo needs a value"
      PICTL_REPO="$2"
      shift 2
      ;;
    --pictl-url)
      [ "$#" -ge 2 ] || die "--pictl-url needs a value"
      PICTL_URL="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (try --help)"
      ;;
  esac
done

[ "$OPT_PULL" = 1 ] && [ "$OPT_NO_PULL" = 1 ] && die "--pull and --no-pull are mutually exclusive"

[ -n "${HOME:-}" ] || die "HOME is not set"
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root (rootless Podman is required)"

case "$BIN_DIR" in
  "~") BIN_DIR="$HOME" ;;
  "~/"*) BIN_DIR="$HOME/${BIN_DIR#\~/}" ;;
esac

is_wsl() {
  [ -n "${WSL_DISTRO_NAME:-}" ] && return 0
  grep -qiE '(microsoft|wsl)' /proc/version 2>/dev/null && return 0
  command -v systemd-detect-virt >/dev/null 2>&1 || return 1
  systemd-detect-virt 2>/dev/null | grep -qE '^(wsl|microsoft)$'
}

is_container() {
  [ -f /.dockerenv ] && return 0
  [ -f /run/.containerenv ] && return 0
  command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --container 2>/dev/null | grep -qvE '^(none|)$'
}

is_vm() {
  virt=""
  dmi=""
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    virt="$(systemd-detect-virt --vm 2>/dev/null || true)"
    case "$virt" in
      ""|none) ;;
      *) MODE_DETAIL="$virt"; return 0 ;;
    esac
  fi
  dmi="$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | tr '\n' ' ' | tr '[:upper:]' '[:lower:]')"
  case "$dmi" in
    *virtualbox*|*vmware*|*kvm*|*qemu*|*xen*|*bochs*|*parallels*|*hyper-v*|*virtual*)
      MODE_DETAIL="dmi"
      return 0
      ;;
  esac
  return 1
}

case "$OPT_MODE" in
  auto|container|native) ;;
  *) die "unknown --mode value '$OPT_MODE' (expected auto, container, or native)" ;;
esac

MODE="$OPT_MODE"
MODE_DETAIL=""
if [ "$MODE" = auto ]; then
  if is_wsl; then
    MODE=native
    MODE_DETAIL="WSL"
  elif is_container; then
    die "setup.sh must run on the host or WSL, not inside a container"
  elif is_vm; then
    MODE=native
    MODE_DETAIL="${MODE_DETAIL:-VM}"
  else
    MODE=container
    MODE_DETAIL="bare metal"
  fi
fi
MODE_PORT=8787
if [ "$MODE" = native ]; then
  MODE_PORT=8788
fi
MODELABEL="native"
[ "$MODE" = container ] && MODELABEL="container"
say "Mode: $MODELABEL${MODE_DETAIL:+ ($MODE_DETAIL)}"

if [ "$MODE" = container ] && [ "$OPT_UPGRADE" = 1 ]; then
  warn "--upgrade is native-only; use --pull to refresh the container image."
fi

if [ "$MODE" = native ]; then
  [ -z "$OPT_IMAGE" ] || die "--image is container-only"
  [ -z "$OPT_SOURCE_IMAGE" ] || die "--source-image is container-only"
  [ "$OPT_PULL" = 0 ] || die "--pull is container-only"
  [ "$OPT_BUILD" = 0 ] || die "--build is container-only"
  [ "$OPT_NO_PULL" = 0 ] || die "--no-pull is container-only"
fi

if [ -z "$PICTL_URL" ]; then
  PICTL_URL="https://raw.githubusercontent.com/${PICTL_REPO}/${PICTL_REF}/bin/pictl"
fi

command -v bash >/dev/null 2>&1 || die "bash is required to run pictl"

HAS_TTY=0
if [ -t 0 ] || ( : </dev/tty ) 2>/dev/null; then
  HAS_TTY=1
fi

ask() {
  prompt="$1"
  default="$2"
  answer=""
  if [ -t 0 ]; then
    printf '%s ' "$prompt" >&2
    IFS= read -r answer || answer=""
  elif ( : </dev/tty ) 2>/dev/null; then
    printf '%s ' "$prompt" >/dev/tty
    IFS= read -r answer < /dev/tty || answer=""
  else
    return 1
  fi
  [ -n "$answer" ] || answer="$default"
  printf '%s' "$answer"
}

confirm() {
  [ "$HAS_TTY" = 1 ] || return 1
  answer="$(ask "$1" "$2")" || return 1
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

TMP=""
INSTALL_TMP=""
NATIVE_TMP=""
cleanup() {
  if [ -n "$TMP" ]; then
    rm -f "$TMP"
  fi
  if [ -n "$INSTALL_TMP" ]; then
    rm -f "$INSTALL_TMP"
  fi
  if [ -n "$NATIVE_TMP" ]; then
    rm -f "$NATIVE_TMP"
  fi
  return 0
}
trap cleanup EXIT
trap 'cleanup; exit 130' HUP INT TERM

# Locate a local checkout when run as ./setup.sh. In pipe mode this normally
# finds nothing and pictl is downloaded from PICTL_URL.
SCRIPT_DIR=""
case "${0##*/}" in
  sh|dash|bash|ash|-sh) SCRIPT_DIR="" ;;
  *)
    case "$0" in
      */*) SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)" || SCRIPT_DIR="" ;;
      *) SCRIPT_DIR="$(pwd)" ;;
    esac
    ;;
esac

LOCAL_PICTL=""
LOCAL_REPO=""
if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/bin/pictl" ]; then
  LOCAL_PICTL="$SCRIPT_DIR/bin/pictl"
  if [ -f "$SCRIPT_DIR/Dockerfile" ] && [ -f "$SCRIPT_DIR/docker/entrypoint.sh" ]; then
    LOCAL_REPO="$SCRIPT_DIR"
  fi
fi

say "Installing pictl ..."
mkdir -p "$BIN_DIR"

if [ -n "$LOCAL_PICTL" ]; then
  SRC="$LOCAL_PICTL"
else
  command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 \
    || die "curl or wget is required to download pictl"
  TMP="$(mktemp "${TMPDIR:-/tmp}/pictl.XXXXXX")" || die "mktemp failed"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$PICTL_URL" -o "$TMP" || die "failed to download $PICTL_URL"
  else
    wget -qO "$TMP" "$PICTL_URL" || die "failed to download $PICTL_URL"
  fi
  SRC="$TMP"
fi

bash -n "$SRC" || die "pictl is not valid Bash: $SRC"

INSTALL_TMP="$(mktemp "$BIN_DIR/.pictl.XXXXXX")" || die "mktemp failed in $BIN_DIR"
cp "$SRC" "$INSTALL_TMP" || die "failed to copy pictl"
chmod 0755 "$INSTALL_TMP"
mv -f "$INSTALL_TMP" "$BIN_DIR/pictl" || die "failed to install $BIN_DIR/pictl"
INSTALL_TMP=""

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) export PATH="$BIN_DIR:$PATH" ;;
esac

add_path_block() {
  rc="$1"
  [ -f "$rc" ] || : > "$rc"
  grep -Fq "# >>> pictl setup >>>" "$rc" && return 0
  {
    printf '\n# >>> pictl setup >>>\n'
    printf 'case ":$PATH:" in *":%s:"*) ;; *) export PATH="%s:$PATH" ;; esac\n' "$BIN_DIR" "$BIN_DIR"
    printf '# <<< pictl setup <<<\n'
  } >> "$rc"
}

add_path_block "$HOME/.profile"
add_path_block "$HOME/.bashrc"
if [ -f "$HOME/.zshrc" ] || command -v zsh >/dev/null 2>&1; then
  add_path_block "$HOME/.zshrc"
fi

say "pictl installed at $BIN_DIR/pictl"

PICTL_MODE="$MODE" \
PI_WEB_PORT="$MODE_PORT" \
PI_WORKSPACE="$HOME/Agentic" \
PI_TUI_WORKSPACE="$HOME/Agentic" \
"$BIN_DIR/pictl" init >/dev/null

read_config_value() {
  key="$1"
  [ -f "$CONFIG_FILE" ] || return 0
  ( . "$CONFIG_FILE" >/dev/null 2>&1 || true; eval "printf '%s' \"\${$key:-}\"" )
}

IMAGE="$OPT_IMAGE"
[ -n "$IMAGE" ] || IMAGE="${PI_IMAGE:-}"
current_image="$(read_config_value PI_IMAGE)"
[ -n "$IMAGE" ] || IMAGE="$current_image"
[ -n "$IMAGE" ] || IMAGE="localhost/pi-agent:latest"

case "$IMAGE" in
  *[!A-Za-z0-9._/:@-]*) die "invalid image reference: $IMAGE" ;;
esac

update_config_image() {
  image="$1"
  tmp="$(mktemp "${TMPDIR:-/tmp}/pictl-config.XXXXXX")" || die "mktemp failed"
  awk -v img="$image" '
    BEGIN { done = 0 }
    /^[[:space:]]*(export[[:space:]]+)?PI_IMAGE=/ {
      if (!done) {
        print "PI_IMAGE=" img
        done = 1
      }
      next
    }
    { print }
    END {
      if (!done) {
        print "PI_IMAGE=" img
      }
    }
  ' "$CONFIG_FILE" > "$tmp" || die "failed to update $CONFIG_FILE"
  mv -f "$tmp" "$CONFIG_FILE" || die "failed to replace $CONFIG_FILE"
  chmod 600 "$CONFIG_FILE" 2>/dev/null || true
}

update_config_value() {
  key="$1"
  value="$2"
  tmp="$(mktemp "${TMPDIR:-/tmp}/pictl-config.XXXXXX")" || die "mktemp failed"
  awk -v key="$key" -v val="$value" '
    BEGIN { done = 0 }
    $0 ~ "^[[:space:]]*(export[[:space:]]+)?" key "=" {
      if (!done) {
        print key "=" val
        done = 1
      }
      next
    }
    { print }
    END {
      if (!done) {
        print key "=" val
      }
    }
  ' "$CONFIG_FILE" > "$tmp" || die "failed to update $CONFIG_FILE"
  mv -f "$tmp" "$CONFIG_FILE" || die "failed to replace $CONFIG_FILE"
  chmod 600 "$CONFIG_FILE" 2>/dev/null || true
}

remove_config_key() {
  key="$1"
  tmp="$(mktemp "${TMPDIR:-/tmp}/pictl-config.XXXXXX")" || die "mktemp failed"
  awk -v key="$key" '
    $0 ~ "^[[:space:]]*(export[[:space:]]+)?" key "=" { next }
    { print }
  ' "$CONFIG_FILE" > "$tmp" || die "failed to update $CONFIG_FILE"
  mv -f "$tmp" "$CONFIG_FILE" || die "failed to replace $CONFIG_FILE"
  chmod 600 "$CONFIG_FILE" 2>/dev/null || true
}

migrate_config() {
  migrated=0
  ws="$(read_config_value PI_WORKSPACE)"
  if [ -z "$ws" ] || [ "${ws%/}" = "$HOME/pi-workspace" ] || [ "${ws%/}" = "$HOME/Agentic/PWU" ]; then
    update_config_value PI_WORKSPACE "$HOME/Agentic"
    say "Migrated PI_WORKSPACE to $HOME/Agentic"
    migrated=1
    if [ -d "$HOME/pi-workspace" ]; then
      say "Old workspace still exists at $HOME/pi-workspace; move files manually if needed."
    fi
  fi

  mode="$(read_config_value PI_SELINUX_MODE)"
  if [ "$mode" = "Z" ]; then
    update_config_value PI_SELINUX_MODE z
    say "Migrated PI_SELINUX_MODE from Z (private) to z (shared)."
    migrated=1
  fi

  if grep -Eq '^[[:space:]]*(export[[:space:]]+)?PI_WORKSPACE_VOLUME=' "$CONFIG_FILE" 2>/dev/null; then
    remove_config_key PI_WORKSPACE_VOLUME
    say "Removed PI_WORKSPACE_VOLUME; the workspace is now a host bind mount (the old volume is not deleted)."
    migrated=1
  fi

  mkdir -p "$HOME/Agentic"
  if [ "$migrated" = 0 ]; then
    say "No legacy config values needed migration."
  fi
}

warn_legacy_config() {
  legacy=0
  ws="$(read_config_value PI_WORKSPACE)"
  [ "${ws%/}" = "$HOME/pi-workspace" ] && legacy=1
  [ "$(read_config_value PI_SELINUX_MODE)" = "Z" ] && legacy=1
  grep -Eq '^[[:space:]]*(export[[:space:]]+)?PI_WORKSPACE_VOLUME=' "$CONFIG_FILE" 2>/dev/null && legacy=1
  if [ "$legacy" = 1 ]; then
    say "Legacy config defaults detected. Rerun with --migrate to update them."
  fi
}

if [ "$IMAGE" != "$current_image" ]; then
  update_config_image "$IMAGE"
  say "Configured PI_IMAGE=$IMAGE"
fi

if [ "$OPT_MIGRATE" = 1 ]; then
  migrate_config
else
  warn_legacy_config
fi

old_mode="$(read_config_value PICTL_MODE)"
[ -n "$old_mode" ] || old_mode=container
if [ "$old_mode" != "$MODE" ]; then
  say "Switching mode from $old_mode to $MODE; stopping any existing pictl service."
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user stop pictl 2>/dev/null || true
    systemctl --user disable pictl 2>/dev/null || true
  fi
  if command -v podman >/dev/null 2>&1; then
    podman stop pi-web-ui 2>/dev/null || true
  fi
fi

update_config_value PICTL_MODE "$MODE"
update_config_value PI_WEB_PORT "$MODE_PORT"
update_config_value PI_WORKSPACE "$HOME/Agentic"
update_config_value PI_TUI_WORKSPACE "$HOME/Agentic"

if [ "$MODE" = native ]; then
  update_config_value PI_WEB_HOST "127.0.0.1"
  update_config_value PI_WEB_BIND "127.0.0.1"
  update_config_value PI_NATIVE_AGENT_DIR "$HOME/.pi/agent"
  update_config_value PI_NATIVE_WEB_DATA_DIR "$HOME/.pi-web"
  mkdir -p "$HOME/Agentic" "$HOME/.pi/agent" "$HOME/.pi-web"

  helper=""
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/scripts/native-setup.sh" ]; then
    helper="$SCRIPT_DIR/scripts/native-setup.sh"
  else
    helper="$(mktemp "${TMPDIR:-/tmp}/pictl-native-setup.XXXXXX")"
    NATIVE_TMP="$helper"
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL "https://raw.githubusercontent.com/${PICTL_REPO}/${PICTL_REF}/scripts/native-setup.sh" -o "$helper" || die "failed to download native-setup.sh"
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$helper" "https://raw.githubusercontent.com/${PICTL_REPO}/${PICTL_REF}/scripts/native-setup.sh" || die "failed to download native-setup.sh"
    else
      die "native setup requires curl or wget, or a repository clone"
    fi
  fi

  if [ "$OPT_UPGRADE" = 1 ]; then
    bash "$helper" --upgrade
  else
    bash "$helper"
  fi

  say ""
  say "Native mode is ready."
  say "Next: $BIN_DIR/pictl service install"
  say "Then: $BIN_DIR/pictl  (TUI in $HOME/Agentic)"
  say "Web UI: http://127.0.0.1:$MODE_PORT"
  exit 0
fi

say "Expected image: $IMAGE"

if ! command -v podman >/dev/null 2>&1; then
  say "podman not found; pictl is installed but cannot run containers yet."
  say "Install Podman with your distribution, then rerun setup.sh."
  exit 1
fi

if ! podman info >/dev/null 2>&1; then
  say "podman is installed but not usable for this user. Check 'podman info'."
  exit 1
fi

image_exists() {
  podman image exists "$1" >/dev/null 2>&1
}

image_repo() {
  case "$1" in
    *@*) return 0 ;;
  esac
  last="${1##*/}"
  case "$last" in
    *:*) printf '%s' "${1%:*}" ;;
    *) printf '%s' "$1" ;;
  esac
}

local_candidates() {
  repo="$(image_repo "$IMAGE")"
  [ -n "$repo" ] || return 0
  podman images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
    | grep -F "${repo}:" \
    | grep -v -x -F "${IMAGE}" \
    | grep -v '<none>' \
    | sort -u || true
}

if image_exists "$IMAGE"; then
  say "Image is already present: $IMAGE"
  if [ "$OPT_PULL" = 1 ]; then
    say "Refreshing image: $IMAGE"
    podman pull "$IMAGE" || die "podman pull failed: $IMAGE"
  fi
else
  say "Image is missing locally: $IMAGE"

  # First offer to tag a local image that already has a different tag.
  if [ -z "$OPT_SOURCE_IMAGE" ]; then
    candidates="$(local_candidates)"
    if [ -n "$candidates" ]; then
      say "Found local image(s) for the same repository:"
      printf '%s\n' "$candidates" | sed 's/^/  /' >&2
      if [ "$HAS_TTY" = 1 ]; then
        source_image="$(ask "Tag which one as $IMAGE? [Enter for first, n to skip]" "$(printf '%s\n' "$candidates" | head -n1)")"
        case "$source_image" in
          n|N) source_image="" ;;
        esac
        if [ -n "$source_image" ]; then
          if image_exists "$source_image"; then
            podman tag "$source_image" "$IMAGE" || die "failed to tag $source_image as $IMAGE"
            say "Tagged $source_image as $IMAGE"
          else
            say "No such local image: $source_image"
          fi
        fi
      else
        say "Rerun with --source-image <ref> to tag one of them."
      fi
    fi
  fi

  if [ -n "$OPT_SOURCE_IMAGE" ] && ! image_exists "$IMAGE"; then
    if ! image_exists "$OPT_SOURCE_IMAGE"; then
      case "$OPT_SOURCE_IMAGE" in
        localhost/*) die "source image $OPT_SOURCE_IMAGE is not local" ;;
      esac
      if [ "$OPT_NO_PULL" = 1 ]; then
        die "source image $OPT_SOURCE_IMAGE is missing; pull it or remove --no-pull"
      fi
      if [ "$OPT_PULL" = 1 ] || [ "$OPT_YES" = 1 ] \
         || confirm "Pull $OPT_SOURCE_IMAGE now?" y; then
        podman pull "$OPT_SOURCE_IMAGE" || die "podman pull failed: $OPT_SOURCE_IMAGE"
      else
        die "source image $OPT_SOURCE_IMAGE is missing; pull it or use --pull"
      fi
    fi
    podman tag "$OPT_SOURCE_IMAGE" "$IMAGE" || die "failed to tag $OPT_SOURCE_IMAGE as $IMAGE"
    say "Tagged $OPT_SOURCE_IMAGE as $IMAGE"
  fi

  can_build=0
  if [ -n "$LOCAL_REPO" ]; then
    can_build=1
  fi

  if ! image_exists "$IMAGE"; then
    if [ "$OPT_BUILD" = 1 ]; then
      [ "$can_build" = 1 ] || die "--build requires a repository checkout with Dockerfile and docker/entrypoint.sh"
      PI_IMAGE="$IMAGE" "$LOCAL_REPO/bin/pictl" build || die "local build failed"
    elif [ "$OPT_NO_PULL" = 1 ]; then
      say "Image is missing and --no-pull was requested."
      say "Pull it with: podman pull $IMAGE"
      if [ "$can_build" = 1 ]; then
        say "Or build it with: PI_IMAGE=$IMAGE $LOCAL_REPO/bin/pictl build"
      fi
      exit 1
    elif [ "$OPT_PULL" = 1 ] || [ "$OPT_YES" = 1 ]; then
      case "$IMAGE" in
        localhost/*)
          if [ "$can_build" = 1 ]; then
            PI_IMAGE="$IMAGE" "$LOCAL_REPO/bin/pictl" build || die "local build failed"
          else
            die "cannot pull localhost image; use a repository checkout and --build"
          fi
          ;;
        *)
          podman pull "$IMAGE" || die "podman pull failed: $IMAGE"
          ;;
      esac
    elif [ "$HAS_TTY" = 1 ]; then
      case "$IMAGE" in
        localhost/*)
          if [ "$can_build" = 1 ]; then
            if confirm "Build $IMAGE from this checkout now?" y; then
              PI_IMAGE="$IMAGE" "$LOCAL_REPO/bin/pictl" build || die "local build failed"
            fi
          else
            say "localhost image is missing; run this script from the repository and use --build."
          fi
          ;;
        *)
          if confirm "Pull $IMAGE now?" y; then
            podman pull "$IMAGE" || die "podman pull failed: $IMAGE"
          elif [ "$can_build" = 1 ] && confirm "Build it locally instead?" n; then
            PI_IMAGE="$IMAGE" "$LOCAL_REPO/bin/pictl" build || die "local build failed"
          fi
          ;;
      esac
    else
      say "Image is missing and no interactive terminal is available."
      say "Pull it with: podman pull $IMAGE"
      if [ "$can_build" = 1 ]; then
        say "Or build it with: PI_IMAGE=$IMAGE $LOCAL_REPO/bin/pictl build"
      fi
      exit 1
    fi
  fi
fi

image_exists "$IMAGE" || die "image is still missing: $IMAGE"
say "Image is ready: $IMAGE"

say ""
say "Next steps:"
say "  $BIN_DIR/pictl service install   # start pi-web-ui at login"
say "  $BIN_DIR/pictl start"
say "  $BIN_DIR/pictl status"

say ""
say "Launcher: $BIN_DIR/pictl"
say "Config:   $CONFIG_FILE"
say "Image:    $IMAGE"
say "If this is a new shell, open a new terminal or source your shell profile to pick up PATH."
