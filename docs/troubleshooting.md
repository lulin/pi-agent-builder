# Troubleshooting

## First checks

```bash
./bin/pictl config
./bin/pictl status
./bin/pictl logs
podman info
podman ps --all
podman volume inspect pictl-data
```

`pictl config` shows the effective settings. A value printed there overrides what you think is in `config.env`: environment variables win for one invocation.

## `podman info` fails / rootless Podman

`pictl` refuses to run as root. Check that the current user has subordinate UID/GID ranges:

```bash
grep "$USER" /etc/subuid /etc/subgid
podman info
```

If the ranges are missing, add them with `usermod --add-subuids ... --add-subgids ...` (the exact command depends on the distribution) and start a new login session.

On WSL, rootless Podman also needs cgroup v2. Verify with:

```bash
stat -fc %T /sys/fs/cgroup
# cgroup2fs
```

If `podman info` works but containers fail to start, check `dmesg` for user-namespace restrictions and whether `/etc/containers/` configuration matches your distribution.

If the container fails with `catatonit: executable file not found`, install it (`sudo zypper install catatonit`, `sudo apt install catatonit`, and so on); `--init` uses it to reap child processes.

## SELinux: `Permission denied` on a bind mount

The wrapper adds `:z` automatically when SELinux is enforcing. If a mount still fails:

```bash
getenforce
ls -ldZ ~/Agentic/PWU
podman logs pi-web-ui
ausearch -m avc -ts recent 2>/dev/null | tail
```

Try a dedicated workspace path (not `$HOME`), then:

```bash
./bin/pictl stop
PI_WORKSPACE=$HOME/Agentic/PWU ./bin/pictl start
```

Controls:

```bash
PI_SELINUX=1 ./bin/pictl start        # force relabeling
PI_SELINUX=0 ./bin/pictl start        # disable for a test
PI_SELINUX_MODE=Z ./bin/pictl start   # private label
```

Named volumes do not need relabeling. Do not use `:z` or `:Z` on `~/.ssh` or other system directories: either changes the SELinux label and can break host tools.

## `/data` is not writable / permission errors

The image creates `/data/home`, `/data/pi-agent`, and `/data/pi-web` owned by UID 1000. A named volume copies that ownership on first use. If you replaced it with a host directory, make sure it is writable by your user:

```bash
mkdir -p ~/pi-data
ls -ld ~/pi-data
```

If a named volume was created with the wrong ownership, remove and recreate it (this deletes its data):

```bash
./bin/pictl stop
podman volume rm pictl-data
./bin/pictl start
```

For a bind-mounted data directory, check ownership inside the container:

```bash
podman run --rm -v "$HOME/pi-data:/data:z" --userns=keep-id:uid=1000,gid=1000 \
  localhost/pi-agent:latest id
```

## Bind-mounted files have the wrong owner

`PI_CONTAINER_UID` and `PI_CONTAINER_GID` default to `auto`. `pictl` reads the
image labels `io.pictl.uid` / `io.pictl.gid` and maps your host user onto that
UID/GID with `keep-id`. Check them with:

```bash
podman image inspect --format '{{index .Config.Labels "io.pictl.uid"}}' "$PI_IMAGE"
podman image inspect --format '{{index .Config.Labels "io.pictl.gid"}}' "$PI_IMAGE"
./bin/pictl config
```

If you set a numeric `PI_CONTAINER_UID` that does not match the image, files in
the bind mount can be owned by the wrong UID. Set it back to `auto` or rebuild
with matching `PI_UID`/`PI_GID` build arguments.

## `--userns=keep-id:uid=...` is unsupported

The wrapper requires Podman >= 4.3 for the `uid=`/`gid=` form of `keep-id`. Check:

```bash
podman --version
```

Upgrade Podman, or temporarily disable the mapping:

```bash
PI_USERNS=none ./bin/pictl start
```

With `PI_USERNS=none`, files written into a bind mount may be owned by a subordinate UID. Prefer upgrading Podman.

## Port 8787 is already in use

The default host network binds `127.0.0.1:8787`. Find the process:

```bash
ss -ltnp 'sport = :8787'
```

Then change the port:

```bash
PI_WEB_PORT=9000 ./bin/pictl restart
```

Update `~/.config/pictl/config.env` if the change should persist.

## The Web UI returns 401 / asks for a token

This happens when `pi-web-ui` listens on a non-loopback address (`0.0.0.0` or a LAN IP), or when `PI_NETWORK=bridge`.

```bash
./bin/pictl token
```

Paste the token at the login prompt. To avoid the token for local-only use, keep:

```bash
PI_NETWORK=host
PI_WEB_HOST=127.0.0.1
```

## `/setup` returns 403

`pi-web-ui` only allows `/setup` from loopback addresses, and it rejects reverse-proxy headers. With the default host network and `127.0.0.1`, it works. With `PI_NETWORK=bridge`, the request reaches the container from the Podman gateway, so `/setup` is rejected by design. Use host networking, or configure access through pi-web-ui's normal settings instead of `/setup`.

## The systemd user service does not start

```bash
systemctl --user status pictl
journalctl --user -u pictl -n 100 --no-pager
systemctl --user show-environment
```

Common causes:

- Podman is not usable by the user (see above).
- The path to `pictl` moved after installation. Re-run `./bin/pictl service install`.
- The service was installed without `XDG_RUNTIME_DIR` / a user systemd instance (common in minimal WSL setups). Enable systemd in WSL first.
- The image is missing and the initial pull failed. Run `./bin/pictl pull` manually; systemd's start timeout is 600 seconds.
- The unit hit its start limit after repeated failures. Fix the cause, then run `systemctl --user reset-failed pictl` before starting it again.

A user service starts at login and stops at logout unless lingering is enabled:

```bash
loginctl enable-linger "$USER"
```

## WSL: `systemctl --user` does not work

Enable systemd in `/etc/wsl.conf`:

```ini
[boot]
systemd=true
```

Then from Windows:

```powershell
wsl --shutdown
```

Reopen WSL. For simple TUI use, systemd is not required at all.

## WSL: the Windows browser cannot reach the Web UI

Start the server bound to loopback and use `http://localhost:8787` from Windows. WSL2 normally forwards localhost. If it does not:

```bash
# inside WSL
hostname -I
pi-web-ui --cwd ~/Agentic/PWU --host 0.0.0.0 --no-browser
```

Then use the WSL IP from Windows. Binding `0.0.0.0` exposes the UI to the WSL network; set a password in `/setup` first.

## `pi-web-ui` exits immediately in the container

```bash
./bin/pictl logs
```

Look for missing `node-pty`, a `/data` permission error, or a bad port. The container entry point runs `pi-web-ui --no-browser --host ... --port ... --cwd <PI_WORKSPACE> --data-dir /data/pi-web`. You can run it manually:

```bash
podman run --rm -it \
  --userns=keep-id:uid=1000,gid=1000 \
  --network=host \
  --env PI_WEB_HOST=127.0.0.1 \
  --env PI_WEB_PORT=8787 \
  -v "$HOME/Agentic/PWU:$HOME/Agentic/PWU:z" \
  -v pictl-data:/data \
  localhost/pi-agent:latest pi-web-ui --help
```

## Native `pi-web-ui` install fails on `node-pty`

`node-pty` is a native module. On the host it needs Python 3, `make`, and a C++ compiler:

- Debian/Ubuntu: `sudo apt install build-essential python3`
- openSUSE: `sudo zypper install gcc gcc-c++ make python3`
- Fedora: `sudo dnf install gcc gcc-c++ make python3`

Then rebuild:

```bash
npm rebuild -g --prefix "$HOME/.local" pi-web-ui
```

If npm 12 blocks install scripts, use the allowlist from pi-web-ui's README:

```bash
npm install -g --prefix "$HOME/.local" --allow-scripts=node-pty,@google/genai,protobufjs pi-web-ui@latest
```

## Python version in the image

The image copies `python:3.15-slim-bookworm`. If a package does not have wheels for 3.15 yet, build with 3.14:

```bash
PYTHON_IMAGE=python:3.14-slim-bookworm ./bin/pictl build
./bin/pictl restart
```

`pictl build` forwards `PYTHON_IMAGE`, `BASE_IMAGE`, and the other build arguments from the environment. `uv` can still install other Python versions inside the container:

```bash
./bin/pictl exec uv python install 3.13
```

## Updating Pi and pi-web-ui inside the container

Do not run `pi update` inside the container: Pi is installed into `/usr/local` with npm and the container user is unprivileged. Rebuild the image with new versions instead:

```bash
./bin/pictl build      # tags PI_IMAGE
./bin/pictl restart
```

For ACR, bump `PI_VERSION` / `PI_WEB_UI_VERSION` in the build rule and rebuild, then `./bin/pictl update`.

## Image pull is slow or blocked

Use ACR as described in [acr.md](acr.md). If even ACR is slow, build locally once and only pull base layers through a mirror that works for you. Do not commit credentials or registry tokens to the repository.

## Cleaning up

```bash
./bin/pictl stop
./bin/pictl service uninstall
podman rm -f pi-web-ui
podman volume rm pictl-data      # deletes Pi credentials and UI state
rm -rf ~/Agentic/PWU             # deletes the workspace
```

The workspace is a normal directory; remove it only if you do not need its files.