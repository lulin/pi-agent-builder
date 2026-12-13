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
--pull                pull the exact image if missing
--build               build locally if missing (requires repo)
--no-pull             print instructions instead of pulling
--service             install and start the systemd user unit
--yes                 non-interactive pull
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
`pictl-data`; the workspace defaults to `~/pi-workspace`.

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
cd /path/to/project
pi
```

Optional browser UI on the host:

```bash
pi-web-ui --cwd ~/pi-workspace --no-browser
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
pictl init                 create ~/.config/pictl/ and ~/pi-workspace
pictl link                 symlink this script to ~/.local/bin/pictl
pictl config               show the effective configuration
pictl build [--push]       build the image locally
pictl pull                 pull PI_IMAGE
pictl start                start pi-web-ui in the background
pictl stop                 stop it (data is kept)
pictl restart              restart the container or systemd unit
pictl update               pull a new image, then restart
pictl status               container/service/URL/data summary
pictl logs [-f]            container logs
pictl open                 open the Web UI
pictl token                print the generated token, if the bind is non-loopback
pictl shell                bash inside the running container
pictl exec CMD [ARGS...]   run one command inside the container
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

### TUI mode

Start a disposable `pi` session in any project directory, using the same
persistent credentials as the web UI:

```bash
cd ~/src/some-project
/path/to/pi-agent-builder/bin/pictl tui

# explicit directory and Pi arguments
/path/to/pi-agent-builder/bin/pictl tui ~/src/other -- --model anthropic/claude-sonnet-4-5
```

This runs `podman run --rm -it` with only that directory mounted at
`/workspace`, plus the `pictl-data` volume at `/data`. Nothing is left behind
when `pi` exits. It can run while the web UI container is running.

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
| Workspace | `~/pi-workspace` | Normal file copy/backup |

Each rootless Podman user has their own image store, so every user who runs
`pictl` pulls their own copy of the image.

## Storage and mounts

| What | Default | Where it lives |
|---|---|---|
| Workspace | `~/pi-workspace` | Host bind mount at `/workspace` |
| Container data | Podman volume `pictl-data` | Mounted at `/data` |
| Pi config | `pictl-data` | `/data/pi-agent` (`PI_CODING_AGENT_DIR`) |
| pi-web-ui state | `pictl-data` | `/data/pi-web` |
| Container `HOME` | `pictl-data` | `/data/home` (git/npm/ssh config persists) |
| Secrets | `~/.config/pictl/container.env` | Passed with `--env-file`, mode 0600 |

Replace the data volume with a host directory:

```bash
PI_DATA_DIR=$HOME/pi-data
```

Use a named volume for the workspace instead of a bind mount:

```bash
PI_WORKSPACE_VOLUME=pi-workspace
```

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
`:Z` to bind mounts automatically. Use a dedicated workspace, not your entire
home directory.

```bash
PI_SELINUX=0 ./bin/pictl start        # disable relabeling for testing
PI_SELINUX_MODE=z ./bin/pictl start   # shared label for several containers
```

Named volumes do not need relabeling. If a bind mount still fails, inspect:

```bash
ls -ldZ ~/pi-workspace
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

## Optional China mirrors

The base build accepts optional **runtime** mirror arguments. They are applied
in a final layer, after every tool has been installed, so a slow domestic mirror
cannot break the ACR build. They are empty by default:

| Build arg | Values | Effect |
|---|---|---|
| `APT_MIRROR` | `ustc`, `tuna`, empty | Rewrites Debian sources for later in-container apt use |
| `NPM_REGISTRY` | URL, empty | Writes the global npm registry for runtime npm use |
| `UV_INDEX_URL` | URL, empty | Writes `/etc/uv/uv.toml` and `/etc/pip.conf` for runtime uv/pip use |

Example ACR build args:

```text
APT_MIRROR=ustc
NPM_REGISTRY=https://registry.npmmirror.com
UV_INDEX_URL=https://mirrors.ustc.edu.cn/pypi/simple
```

These arguments do **not** change where the ACR build downloads from; ACR uses
the upstream apt/npm/PyPI registries. They only configure the running container.
`pictl build` also accepts `PIP_INDEX_URL` as a legacy alias for
`UV_INDEX_URL`.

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
