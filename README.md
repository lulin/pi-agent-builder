# pi-agent-builder

Builds the **Pi agent base image**: the complete Pi harness plus the
frequently used base tooling that downstream images should not rebuild.

This repository replaces the old three-image chain:

```text
old:  deven  ->  pi-vanilla  ->  pi-agent (patch layer, this repo)
new:  pi-agent (Pi + Python + uv + pi-web-ui)  ->  downstream images
```

The base is built with the official plain-Docker recipe from
[`docs.pi.dev/latest/containerization`](https://docs.pi.dev/latest/containerization):

```dockerfile
FROM node:24-bookworm-slim
RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent
```

On top of that we add Python, `uv`, `pi-web-ui`, useful CLI tools, and an
unprivileged runtime user. Pi itself only needs to be updated in this
repository now; downstream images inherit it with `FROM`.

## What is in the image

| Component | Source | Notes |
|---|---|---|
| Node.js | `node:24-bookworm-slim` | Pi requires >= 22.19 |
| Python | `python:3.15-slim-bookworm` | Latest stable at build time; override with `PYTHON_IMAGE` |
| uv | PyPI, pinned by `UV_VERSION` | Uses the bundled Python by default |
| Pi | `@earendil-works/pi-coding-agent` | Official install method, pinned by `PI_VERSION` |
| pi-web-ui | npm, pinned by `PI_WEB_UI_VERSION` | Default container entry point |
| Tools | git, curl, jq, ripgrep, fd, ssh, build-essential, vim, rsync | Enough for normal agent work |

Not included on purpose: Go, Rust, Node.js alternatives, Pi extensions, and
project-specific tools. Put those in downstream images. This keeps the base
small and makes Pi upgrades a single ACR build.

## Quick start

### 1. Build through Aliyun ACR

Push this repository to GitHub. In ACR, create a repository such as
`pi-agent` and add a build rule:

| Setting | Value |
|---|---|
| Branch | `main` (or your release branch) |
| Dockerfile path | `Dockerfile` |
| Build context | `/` |
| Image tag | `latest` |
| Trigger | On push |

See [docs/acr.md](docs/acr.md) for the full ACR walkthrough, build args, and
base-image mirroring.

Then on the Linux PC, clone the repository and run the setup script:

```bash
git clone https://github.com/lulin/pi-agent-builder.git
cd pi-agent-builder

podman login registry.cn-hangzhou.aliyuncs.com
./setup.sh --image registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest
```

`setup.sh` installs `pictl` into `~/.local/bin`, creates
`~/.config/pictl/`, checks the image, and offers to pull it, build it locally,
or tag a locally pulled image with the expected tag. Add `--service` to install
the systemd user unit immediately.

Useful flags:

```text
--image REF           expected image; written to config
--source-image REF    pull/tag REF as the expected image
--pull                pull/refresh the exact image (also when present)
--build               build locally if missing (requires repo)
--no-pull             print instructions instead of pulling
--service             install and start the systemd user unit
--yes                 non-interactive pull
--migrate             migrate legacy config defaults from older setups
```

Or install without cloning:

```bash
curl -fsSL https://raw.githubusercontent.com/lulin/pi-agent-builder/main/setup.sh \
  | sh -s -- --image registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest
```

For the `develop` branch, use the matching ref on the `sh` side of the pipe:

```bash
curl -fsSL https://raw.githubusercontent.com/lulin/pi-agent-builder/develop/setup.sh \
  | PICTL_REF=develop sh -s -- --image registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest
```

For a private GitHub repository, use the clone path instead; a plain
`raw.githubusercontent.com` download has no GitHub credentials.

Manual equivalent:

```bash
./bin/pictl init
# edit ~/.config/pictl/config.env: PI_IMAGE=...
./bin/pictl pull
./bin/pictl start
./bin/pictl open          # http://127.0.0.1:8787
./bin/pictl service install
```

`pictl service install` creates the systemd **user** unit `pictl.service` and
starts it at every desktop login. The container data lives in the Podman volume
`pictl-data`; the workspace defaults to `~/Agentic/PWU`.

If Podman is not installed yet:

```bash
./bootstrap.sh --with-podman
```

The setup script needs Podman; it does not install it for you.

### 2. Or build locally first

```bash
./bin/pictl build         # tags localhost/pi-agent:latest
./bin/pictl start
```

The wrapper still works with a locally built image; `pictl pull` is skipped
because `PI_IMAGE` points at `localhost/pi-agent:latest`.

### 3. Host / WSL without the container

`bootstrap.sh` is for Linux hosts and WSL, where Pi runs directly:

```bash
./bootstrap.sh              # optional: --with-web-ui
cd ~/Agentic                # Pi has no global cwd setting; this is the convention
pi
```

`bootstrap.sh` detects WSL and VM guests and stays native: no Podman, no
`pictl`. You can force it explicitly:

```bash
./bootstrap.sh --native
./bootstrap.sh --env wsl
./bootstrap.sh --env vm
./bootstrap.sh --env native
```

`--env` accepts `auto`, `native`, `wsl`, or `vm`. Detection uses
`WSL_DISTRO_NAME`, `/proc/version`, `systemd-detect-virt`, and DMI data; if it
guesses wrong, use `--env`.

`./setup.sh --native` (or `--env wsl|vm`) delegates to the local
`bootstrap.sh` when run from a clone.

`pictl init` creates `~/Agentic`, the default TUI workspace, and the web
workspace `~/Agentic/PWU`.

Optional browser UI on the host:

```bash
pi-web-ui --cwd ~/Agentic/PWU --no-browser
# http://127.0.0.1:8787
```

On WSL, enable systemd in `/etc/wsl.conf` before using background services:

```ini
[boot]
systemd=true
```

Then run `wsl --shutdown` from Windows and reopen WSL.

## The `pictl` launcher

`pictl` is the command wrapper for the container. It uses rootless Podman, maps
your host user to UID/GID 1000, handles SELinux labels, and supervises the
`pi-web-ui` process.

```text
pictl init                 create ~/.config/pictl/, ~/Agentic, and the workspaces
pictl link                 symlink this script to ~/.local/bin/pictl
pictl config               show the effective configuration
pictl build [--push]       build the image locally
pictl pull                 pull PI_IMAGE
pictl start                start pi-web-ui in the background
pictl stop                 stop it (data is kept)
pictl restart              restart the container or systemd unit
pictl update [options]     pull image, migrate config, restart service/container
pictl status               container/service/URL/data summary
pictl logs [-f]            container logs
pictl open                 open the Web UI
pictl token                print the generated token, if the bind is non-loopback
pictl shell                bash inside the running container
pictl exec CMD [ARGS...]   run one command inside the container
pictl                      open TUI in PI_TUI_WORKSPACE (default ~/Agentic)
pictl tui [DIR] [-- ...]   one-shot `pi` TUI container with --rm
pictl backup [FILE]        archive the /data volume or directory
pictl restore FILE         restore an archive
pictl service install      install + start the systemd user unit
pictl service uninstall    remove the unit (data is kept)
pictl service status       unit status
pictl service logs         follow the unit journal
```

Environment variables override `config.env` for one invocation:

```bash
PI_IMAGE=localhost/pi-agent:latest PI_WEB_PORT=9000 ./bin/pictl start
```

`bootstrap.sh` symlinks `pictl` to `~/.local/bin/pictl`. The examples use
`./bin/pictl` so they also work in a fresh clone.

### Updating the image and service

```bash
pictl update [--image REF] [--migrate] [--service|--no-service]
```

`pictl update` pulls `PI_IMAGE`, then:

- If the systemd unit is installed, it refreshes the unit and restarts it.
- If no unit is installed, it restarts the plain container (or starts it).
- `--service` installs the unit even if it was not installed.
- `--no-service` only pulls; it does not restart anything.
- `--image REF` updates `PI_IMAGE` in `config.env` first.
- `--migrate` applies the same legacy config migration as `setup.sh`.

It does not replace the installed `pictl` script itself; run `setup.sh` for a
launcher update. Use `pictl update --help` for the reminder.

### TUI mode

Start a disposable `pi` session in any project directory, using the same
persistent credentials as the web UI:

```bash
# no argument: TUI in the default TUI workspace (~/Agentic)
pictl

# current directory
cd ~/Agentic/some-project
pictl tui

# explicit directory and Pi arguments
/path/to/pi-agent-builder/bin/pictl tui ~/Agentic/other -- --model anthropic/claude-sonnet-4-5

# resume the most recent session for this project
/path/to/pi-agent-builder/bin/pictl tui ~/Agentic/other -- --continue
```

`pictl tui` mounts the selected directory at the **same absolute path** inside
the container and uses that path as the working directory. Pi therefore sees a
unique cwd per project, and its native per-project session grouping works:

```text
/data/pi-agent/sessions/--home-you-Agentic-project-a--/
/data/pi-agent/sessions/--home-you-Agentic-project-b--/
```

The container itself is disposable (`--rm`); the `pictl-data` volume at `/data`
keeps Pi config, credentials, and sessions. It can run while the web UI
container is running. Use `-- --continue` or `/resume` inside Pi to restore a
conversation.

`pictl` with no arguments uses `PI_TUI_WORKSPACE` (default `~/Agentic`).
`pictl tui` without a directory uses the current directory; `pictl tui DIR`
uses `DIR`. All of them mount the selected directory at the same absolute path
inside the container.

`pictl shell` and `pictl exec` are different: they enter the running web UI
container at its `PI_WORKSPACE` path (default `~/Agentic/PWU`), not your host
shell's current directory. Use `pictl tui` when you want the current project.

### Pi sessions and `--rm`

Pi stores sessions under the agent directory, grouped by working directory:

```text
/data/pi-agent/sessions/--<encoded-cwd>--/<timestamp>_<session-id>.jsonl
```

For `pictl tui ~/Agentic/project-a`, the container cwd is
`/home/you/Agentic/project-a`, so `/resume` and `--continue` only see that
project's sessions. The web UI uses its `PI_WORKSPACE` path, so its sessions
are grouped separately.

`--rm` removes only the container. The session files live in the
`pictl-data` volume, so the next `pictl tui` can resume them even though the
container was deleted. Merely removing `--rm` does **not** make `pictl tui`
reuse the previous container: it creates a new container each time. Use
`pi --continue` or `/resume` for conversation recovery.

If you want session files inside the project instead of the volume, use Pi's
`sessionDir` setting rather than a custom `.pi-agent` directory:

`project-a/.pi/settings.json`:

```json
{ "sessionDir": ".pi/sessions" }
```

```gitignore
# project-a/.gitignore
.pi/sessions/
```

This keeps global auth/settings in `/data/pi-agent` and puts only the project's
session transcripts under `project-a/.pi/sessions`. A separate
`PI_CODING_AGENT_DIR=.pi-agent` would also move global credentials and settings
into every project, which is usually not what you want.

### Background service at login

```bash
./bin/pictl service install
systemctl --user status pictl
journalctl --user -u pictl -f
systemctl --user restart pictl
```

The unit runs `pictl run` in the foreground, so systemd supervises Podman
directly. It starts at login and stops at logout unless lingering is enabled:

```bash
loginctl enable-linger "$USER"
```

## Upgrading an existing install

If you installed an earlier version with `setup.sh`, install the latest
launcher, refresh the image, and migrate legacy config defaults in one run:

```bash
./setup.sh \
  --image registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest \
  --pull \
  --migrate
```

Add `--service` if the systemd user unit is already installed; that restarts it
with the new image:

```bash
./setup.sh ... --pull --migrate --service
```

If the launcher is already current and only the image/service needs an update,
`pictl update --migrate` does the image pull, config migration, and service
detection. If you start the web container manually instead, run `pictl restart`
after the image refresh so the new image is used.

What the upgrade does:

- Replaces `~/.local/bin/pictl` with the current launcher.
- `--pull` pulls the image even when that tag already exists locally. Without
  it, `setup.sh` would consider the old local image sufficient.
- `--migrate` changes legacy defaults:
  - `PI_WORKSPACE=~/pi-workspace` becomes `~/Agentic/PWU`
  - `PI_SELINUX_MODE=Z` becomes `z` (shared label)
  - removes `PI_WORKSPACE_VOLUME`, which is no longer supported
- Creates `~/Agentic` and `~/Agentic/PWU`.
- Keeps the `pictl-data` volume; Pi auth, settings, and sessions are not
  deleted.

Without `--migrate`, the script upgrades `pictl` and prints a warning when it
finds legacy values, but leaves `config.env` untouched.

The old workspace is not moved automatically. If `~/pi-workspace` contains
files, move them to `~/Agentic/PWU` yourself. Old TUI sessions remain under the
`--workspace--` session folder; new TUI sessions are grouped by the real
project path.

## Porting `pictl` to another machine

`pictl` is a single Bash script. For an image pulled from ACR you do **not** need
the Dockerfile, `bootstrap.sh`, the entrypoint, or the systemd template.

### Minimum runtime requirements

- Linux or WSL2
- Bash
- Podman >= 4.3
- `curl` (used for readiness checks)
- `tar` only for `pictl backup` / `restore`
- `systemctl --user` only for `pictl service ...`

### What to copy

| Goal | Files |
|---|---|
| Automated setup from a clone | `setup.sh` + `bin/pictl` (or the whole repository) |
| Run an already-installed ACR image, TUI, and service | `bin/pictl` only |
| Build the image locally | the whole repository (`Dockerfile`, `docker/entrypoint.sh`, `bin/pictl`) |
| Set up Podman on a new Linux/WSL host | `bootstrap.sh` |
| Read examples/docs | `examples/`, `docs/` (optional) |

A single-file install:

```bash
install -m 0755 bin/pictl ~/.local/bin/pictl
pictl init
```

`pictl service install` has a built-in systemd unit fallback, so it works even
when only the script was copied. `pictl build` checks for a Dockerfile next to
the script and fails with a clear message; use the repository for local builds.

### Connect the launcher to an ACR image

The launcher and the image are connected only by the image reference in
`PI_IMAGE`. Pulling the image manually does not register it with `pictl`; you
set the same reference in the config:

```bash
podman login registry.cn-hangzhou.aliyuncs.com
podman pull registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest

pictl init
# edit ~/.config/pictl/config.env:
# PI_IMAGE=registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest

pictl start
pictl status
```

Or override for one command:

```bash
PI_IMAGE=registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest pictl start
```

`pictl start` checks `podman image exists "$PI_IMAGE"` and pulls it if missing.
The manual `podman pull` is therefore optional, but useful before
`pictl service install` because the systemd unit may start without an
interactive login. The reference in `PI_IMAGE` must match what you pulled
exactly, including the tag (or digest).

For a private ACR registry, use a persistent auth file if the service must pull
at login:

```bash
podman login --authfile ~/.config/containers/auth.json registry.cn-hangzhou.aliyuncs.com
```

If the image is already present locally, `pictl start` does not need registry
credentials. `pictl update` does.

### State is separate from the launcher

The script and image contain no personal state. On a new machine:

| State | Location | How to move it |
|---|---|---|
| Configuration | `~/.config/pictl/config.env` | Copy or run `pictl init` again |
| Secrets | `~/.config/pictl/container.env` | Copy carefully, or recreate |
| Pi/container data | Podman volume `pictl-data` | `pictl backup` / `restore`, or start fresh |
| Workspace | `~/Agentic/PWU` | Normal file copy/backup |

Each rootless Podman user has their own image store, so every user who runs
`pictl` pulls their own copy of the image.

## Storage and mounts

| What | Default | Where it lives |
|---|---|---|
| Pi general workspace | `~/Agentic` | Host directory; used by `pictl` with no args, and by host Pi after `cd ~/Agentic` |
| pi-web-ui workspace | `~/Agentic/PWU` | Host bind mount at the same absolute path |
| TUI workspace | `pictl`: `PI_TUI_WORKSPACE` (`~/Agentic`); `pictl tui`: current/`DIR` | Same absolute path inside the container |
| Pi agent dir (config + sessions) | Podman volume `pictl-data` | `/data/pi-agent` (`PI_CODING_AGENT_DIR`) |
| pi-web-ui state | `pictl-data` | `/data/pi-web` |
| Container `HOME` | `pictl-data` | `/data/home` (git/npm/ssh config and user tools persist) |
| Secrets | `~/.config/pictl/container.env` | Passed with `--env-file`, mode 0600 |

Inspect the volume's host path:

```bash
podman volume inspect pictl-data --format '{{.Mountpoint}}'
```

Replace the data volume with a host directory:

```bash
PI_DATA_DIR=$HOME/pi-data
```

The workspace is deliberately a normal host path, so file managers and host
tools can access it directly. Only the Pi agent directory, pi-web-ui state, and
container home use a Podman volume.

Archive the data volume:

```bash
./bin/pictl stop
./bin/pictl backup pictl-data-$(date +%F).tar
./bin/pictl start
```

The workspace is a normal host directory; back it up with your usual tools.
Git identity, SSH keys, and npm configuration belong in `/data/home` and
survive container recreation.

### SELinux

When SELinux is enforcing (`/sys/fs/selinux/enforce` is `1`), `pictl` appends
`:z` to bind mounts automatically. The lowercase `z` is a **shared** label, so
the web container and TUI containers can mount the same host path. Use `Z` only
when the path is private to one container.

```bash
PI_SELINUX=0 ./bin/pictl start        # disable relabeling for testing
PI_SELINUX_MODE=Z ./bin/pictl start   # private label for one container
```

Named volumes do not need relabeling. If a bind mount still fails, inspect:

```bash
ls -ldZ ~/Agentic/PWU
podman logs pi-web-ui
```

### Container user and host UID

The image runs as a non-root user. `PI_UID` / `PI_GID` are build arguments
(default `1000`) and are recorded as the labels `io.pictl.uid` and
`io.pictl.gid`.

- `pictl build` defaults `PI_UID` / `PI_GID` to your local `id -u` / `id -g`,
  so a locally built image runs as you.
- ACR cannot see your PC's UID. An ACR build uses `1000` unless you set
  `PI_UID` / `PI_GID` in the build rule.
- At runtime `pictl` reads those labels and uses
  `--userns=keep-id:uid=<image-uid>,gid=<image-gid>`. Your host user is mapped
  onto the image user, so bind mounts remain writable and the `:U` data volume
  is owned correctly.
- To make an ACR image literally run as your UID, add
  `PI_UID=<your uid>` and `PI_GID=<your gid>` to the ACR build arguments.
- `PI_CONTAINER_UID` / `PI_CONTAINER_GID` default to `auto` (read the image
  labels). Set them to explicit numbers only if you deliberately use a
  mismatched image.

### Networking

The default is `PI_NETWORK=host`: `pi-web-ui` binds `127.0.0.1:8787` on the
host. `/setup` works and no token is required.

With `PI_NETWORK=bridge`, `pictl` publishes `PI_WEB_BIND:PI_WEB_PORT` and
`pi-web-ui` listens on `0.0.0.0` inside the container. It then generates an
access token; read it with:

```bash
./bin/pictl token
```

## Downstream images

Downstream repositories should build from this base:

```dockerfile
FROM registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest

# The base ends with USER pi. Switch to root only for system packages.
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends golang-go rustc cargo \
 && rm -rf /var/lib/apt/lists/*
USER pi

# Example: add runtime mirror configuration.
# COPY --chown=pi:pi etc/uv.toml /etc/uv/uv.toml
```

The base already provides `/data/home`, `/data/pi-agent`, `/data/pi-web`, the
non-root `pi` user, and `pi-web-ui`. Downstream images can add tools and
extensions, but should avoid reinstalling Pi itself. Remember to end with
`USER pi` so the container keeps running unprivileged.

Pi extensions are user state. If a downstream image bakes files into
`/data/pi-agent`, a pre-existing `pictl-data` volume will shadow them. Prefer
installing extensions at runtime, or have the downstream entrypoint copy
defaults into `/data` on first start.

## Runtime China mirrors

The base image enables China mirrors **by default**, but only in the final
layer, after every tool has been installed. The ACR build itself always uses
upstream apt/npm/PyPI; it does not need to reach the mirrors.

| Build arg | Default | Effect |
|---|---|---|
| `APT_MIRROR` | `ustc` (alt: `tuna`) | Rewrites Debian sources for later in-container apt use |
| `NPM_REGISTRY` | `https://registry.npmmirror.com` | Writes the global npm registry and sets `NPM_CONFIG_REGISTRY` for runtime npm use |
| `UV_INDEX_URL` | `https://mirrors.ustc.edu.cn/pypi/simple` | Writes `/etc/uv/uv.toml` and `/etc/pip.conf` for runtime uv/pip use |

These defaults are applied by the final `RUN`, which only rewrites files; it
does not download anything. npm also gets `NPM_CONFIG_REGISTRY` as an
environment variable because `NPM_CONFIG_PREFIX=/data/home/.local` moves npm's
global config path out of `/usr/local`. If you need different mirrors, set the
build args in ACR. To disable a mirror, pass an empty build arg directly (for
example `podman build --build-arg UV_INDEX_URL= ...`).

Check the npm value inside a rebuilt container:

```bash
pictl exec npm config get registry
pictl exec printenv NPM_CONFIG_REGISTRY
```

The image also sets China defaults for tools that are not installed by the base
but may be added later:

```text
GOPROXY=https://goproxy.cn,direct
GOSUMDB=sum.golang.google.cn
RUSTUP_DIST_SERVER=https://mirrors.ustc.edu.cn/rust-static
RUSTUP_UPDATE_ROOT=https://mirrors.ustc.edu.cn/rust-static/rustup
CARGO_MIRROR_URL=sparse+https://mirrors.ustc.edu.cn/crates.io-index/
```

`CARGO_MIRROR_URL` is written to `~/.cargo/config.toml` by the entrypoint only
when that file does not exist. Override these variables in
`~/.config/pictl/container.env` if needed.

`pictl build` also accepts `PIP_INDEX_URL` as a legacy alias for
`UV_INDEX_URL`.

## Installing tools without root

The runtime user `pi` has no `sudo`, and `/usr/local` is owned by root and
managed by the image. Install extra tools as the user; they persist in the
`pictl-data` volume under `/data/home`:

| Tool | Command | Persisted location |
|---|---|---|
| npm | `npm install -g ...` | `/data/home/.local` (`NPM_CONFIG_PREFIX`) |
| pip | `pip install ...` | `/data/home/.local` (`PIP_USER=1`) |
| uv | `uv tool install ...` | `/data/home/.local` |
| Go | `go install ...` | `/data/home/.local/bin` (`GOBIN`) |
| Rust | `cargo install ...` | `/data/home/.cargo` |
| rustup | `rustup ...` | `/data/home/.rustup` |

`/data/home/.local/bin`, `.cargo/bin`, `.local/go/bin`, and `go/bin` are on
`PATH`. These installs survive container recreation because `/data/home` lives
in the `pictl-data` volume.

Do not mount a volume over `/usr/local`. It contains Node, Python, `uv`, Pi,
`pi-web-ui`, and their modules; a volume would hide the image versions or keep
stale copies after an image update. For system packages, add them to a
downstream image instead.

## npm still uses registry.npmjs.org

`NPM_CONFIG_PREFIX=/data/home/.local` changes npm's global config location, so
an npmrc written at build time in `/usr/local/etc/npmrc` is not enough. The
rebuilt image also sets `NPM_CONFIG_REGISTRY`.

Check:

```bash
pictl exec npm config get registry
pictl exec printenv NPM_CONFIG_REGISTRY
```

On an older image, set it explicitly and restart:

```bash
# ~/.config/pictl/container.env
NPM_CONFIG_REGISTRY=https://registry.npmmirror.com
```

```bash
pictl restart
```

For a permanent fix, rebuild and pull the current image.

## API keys

The default is `~/.config/pictl/container.env` (mode 0600), passed with
`--env-file`. It is outside the image and Git, and only your rootless Podman
user can read it. The keys are still visible to processes in the container and
in the container's environment; treat that as a trusted boundary.

For stronger separation, Podman secrets are a reasonable next step:

```bash
podman secret create pictl-env ~/.config/pictl/container.env
```

A secret can be mounted at `/run/secrets/pictl-env` and loaded by the
entrypoint before starting Pi. That keeps keys out of `podman inspect` env, but
it requires entrypoint wiring and the secret is not encrypted at rest by
default. For most single-user workstations, the 0600 env file is the simpler
balance; use secrets or an encrypted store if the host is shared.

## Container reuse and `--rm`

Image layers are read-only; a running container gets a writable layer through
overlayfs. Creating a container does not copy the image, and `--rm` discards
only the container's writable layer. Disk writes happen for actual changes,
logs, and runtime state.

`pictl tui` keeps `--rm` because it starts a fresh, disposable container each
time. Removing `--rm` alone would leave stopped containers behind but would not
reuse them. Reusing a container saves its writable layer (for example files
written to `/tmp` or other non-volume paths), but that layer is not a good
place for persistent tools. Use the persistent `/data/home` user installs above,
or rebuild a downstream image for system packages.

## Security notes

- Rootless Podman and a non-root container user are mandatory. `pictl` refuses
  to run as root.
- The container does not mount the host's `~/.pi/agent`; credentials stay in
  `pictl-data`. Log in once through the Web UI or `pictl shell` + `pi` + `/login`.
- API keys can be supplied through `~/.config/pictl/container.env` (mode 0600).
- `PI_NETWORK=host` shares the host network namespace. The default bind is
  loopback-only. Local model servers on `127.0.0.1` are reachable from the
  container.
- TUI mode mounts the selected project directory read-write; the agent can
  modify it.
- Every container uses `--security-opt=no-new-privileges`; there is no
  `--privileged`, Docker socket, or host PID namespace.

## Repository layout

```text
pi-agent-builder/
├── Dockerfile                # base layer: Pi + Python + uv + pi-web-ui
├── docker/entrypoint.sh      # default entry point: pi-web-ui
├── setup.sh                  # install pictl and connect it to an image
├── bin/pictl                 # container and service launcher
├── bootstrap.sh              # Linux host / WSL setup
├── systemd/pictl.service.in  # user unit installed by `pictl service install`
├── docs/acr.md               # Aliyun ACR walkthrough
├── docs/troubleshooting.md
└── examples/                 # config.env / container.env examples
```

## Updating Pi

1. Bump `PI_VERSION` (and `PI_WEB_UI_VERSION` when needed) in the ACR build
   rule or Dockerfile.
2. Rebuild `pi-agent` once.
3. Run `pictl update` on the PC.

Downstream images only need to be rebuilt when their own contents change.

## License

See [LICENSE](LICENSE).
