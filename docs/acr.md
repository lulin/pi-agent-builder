# Building through Aliyun ACR

The goal: GitHub holds the source, Aliyun Container Registry (ACR) builds the
image on its side, and your Linux PC pulls the result from ACR. This avoids
pulling large base images from Docker Hub over a constrained network.

The steps below use `registry.cn-hangzhou.aliyuncs.com` as an example. Replace
the region, namespace, and repository with your own.

## 0. Prerequisites

- The `pi-agent-builder` repository on GitHub (public is simplest).
- An Aliyun account with ACR enabled.
- A namespace and a repository in ACR, for example:
  - namespace: `your-namespace`
  - repository: `pi-agent`
- `podman` on the Linux PC.

## 1. Push the repository to GitHub

This repository already has git history. Push the branch you want ACR to build:

```bash
git push origin main   # or the branch configured in the ACR build rule
```

ACR will clone the repository when it builds, so the `Dockerfile` must be at the
path configured in the build rule (this repo keeps it at the root).

## 2. Create the ACR instance and repository

In the ACR console:

1. Create an instance. The Personal Edition (个人版) is enough for one
   repository; use Enterprise Edition (企业版) if you need image sync,
   multi-architecture builds, or private network access.
2. Create a namespace, for example `your-namespace`.
3. Create a repository named `pi-agent`. Set it to private unless you
   intentionally want a public image.
4. Note the registry host shown by the console, for example
   `registry.cn-hangzhou.aliyuncs.com`.

## 3. Add a build rule

The exact labels differ between ACR editions; look for **Build / 构建** or
**Build rules / 构建规则** on the repository page.

Use these values:

| Setting | Value |
| --- | --- |
| Code source / 代码源 | GitHub |
| Repository | `<you>/pi-agent-builder` |
| Branch / 分支 | `main` (or your release branch) |
| Dockerfile path | `Dockerfile` |
| Build context / 构建上下文 | `/` (the repository root) |
| Image tag | `latest` (add a date or commit tag if you want history) |
| Trigger | On push / 代码变更时自动构建 |

Authorize ACR to read the GitHub repository if it is private. For a public
repository, no GitHub token is needed.

Start the first build manually. ACR clones the repository, builds the image,
and pushes it to `<registry>/<namespace>/pi-agent:latest`.

There is no `pi-vanilla` predecessor anymore. This build is standalone; do not
configure an ordering dependency on the old three-image chain. The old
`PI_PACKAGES` build argument is no longer used and can be removed from ACR
rules.

### Build arguments

The Dockerfile exposes these arguments:

| Argument | Default | Purpose |
| --- | --- | --- |
| `BASE_IMAGE` | `node:24-bookworm-slim` | Node base used by the official Pi recipe |
| `PYTHON_IMAGE` | `python:3.15-slim-bookworm` | Python source image |
| `PI_VERSION` | `1.10.0` | `@earendil-works/pi-coding-agent` version |
| `PI_WEB_UI_VERSION` | `0.122.0` | `pi-web-ui` npm version |
| `TYPEBOX_VERSION` | `1.3.27` | `typebox` version (matches Pi 1.10) |
| `UV_VERSION` | `0.13.15` | `uv` version from PyPI |
| `UV_INDEX_URL` | `https://mirrors.ustc.edu.cn/pypi/simple` | Runtime uv/pip index; writes `/etc/uv/uv.toml` and `/etc/pip.conf` |
| `NPM_REGISTRY` | `https://registry.npmmirror.com` | Runtime global npm registry |
| `APT_MIRROR` | `ustc` | Runtime Debian mirror (`ustc` or `tuna`) |
| `PI_UID`, `PI_GID` | `1000` | Image user. Set to your local `id -u` / `id -g` if the ACR image should literally run as you; otherwise `pictl` maps your host user onto 1000 with `keep-id`. |

The three mirror arguments are applied in a final layer, after all tools are
installed. They configure the running container, not the ACR builder; the
builder always uses upstream registries. Their defaults are:

```text
APT_MIRROR=ustc
NPM_REGISTRY=https://registry.npmmirror.com
UV_INDEX_URL=https://mirrors.ustc.edu.cn/pypi/simple
```

You do not need to add them to the ACR build rule unless you want different
values. The final layer only writes config files, so it does not depend on the
mirrors being reachable from the ACR builder.

`PIP_INDEX_URL` is accepted by `pictl build` as a legacy alias for
`UV_INDEX_URL`.

If you want different mirror values and the ACR build form has a
**Build arguments / 构建参数** field, add them there. If it does not (some
Personal Edition consoles), edit the `ARG` defaults in the Dockerfile and
commit the change.

## 4. Make the base images reachable from ACR

The ACR build machine must be able to pull:

- `node:24-bookworm-slim` from Docker Hub
- `python:3.15-slim-bookworm` from Docker Hub

If it cannot, use one of these approaches.

### Option A: sync the base images into ACR

Use ACR Enterprise **Image Sync / 镜像同步** to copy the two Docker Hub images
into your ACR namespace. Then build with:

```text
BASE_IMAGE=registry.cn-hangzhou.aliyuncs.com/your-namespace/node:24-bookworm-slim
PYTHON_IMAGE=registry.cn-hangzhou.aliyuncs.com/your-namespace/python:3.15-slim-bookworm
```

### Option B: push the base images from a machine that can pull them

On a machine with Docker Hub access:

```bash
podman pull node:24-bookworm-slim
podman tag  node:24-bookworm-slim registry.cn-hangzhou.aliyuncs.com/your-namespace/node:24-bookworm-slim
podman push registry.cn-hangzhou.aliyuncs.com/your-namespace/node:24-bookworm-slim

podman pull python:3.15-slim-bookworm
podman tag  python:3.15-slim-bookworm registry.cn-hangzhou.aliyuncs.com/your-namespace/python:3.15-slim-bookworm
podman push registry.cn-hangzhou.aliyuncs.com/your-namespace/python:3.15-slim-bookworm
```

Then use the same build arguments as Option A.

## 5. Pull the image on the Linux PC

Log in with the ACR credentials from the console:

```bash
podman login registry.cn-hangzhou.aliyuncs.com
```

The easiest path is the setup script, which installs `pictl` and checks/pulls
the image:

```bash
./setup.sh --mode container --image registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest
```

Manual equivalent: set the image in `~/.config/pictl/config.env`, then pull and
start:

```bash
PI_IMAGE=registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest

./bin/pictl pull
./bin/pictl start
./bin/pictl status
```

## 6. Update the image

When you push a new commit, ACR rebuilds `latest`. On the PC:

```bash
./bin/pictl update
```

`update` pulls the image and restarts the container or the active systemd user
unit.

## 7. Fallback: build locally and push

If ACR cannot reach the base images or GitHub at all, build on a machine that
can and push the result:

```bash
./bin/pictl build \
  --tag registry.cn-hangzhou.aliyuncs.com/your-namespace/pi-agent:latest \
  --push
```

This requires `podman login` first. It is also a useful way to test Dockerfile
changes before committing.

## Troubleshooting ACR builds

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Build fails at `FROM node:...` | ACR cannot reach Docker Hub | Use Option A/B and override `BASE_IMAGE` |
| Build fails at `FROM python:...` | Same, for the Python image | Override `PYTHON_IMAGE` |
| Build fails at `pip install uv` | ACR cannot reach PyPI | Fix the ACR builder network; runtime mirrors are applied only after installation |
| Build fails at `npm install` | ACR cannot reach npm | Fix the ACR builder network; runtime mirrors are applied only after installation |
| Build fails at `apt-get` | ACR cannot reach Debian | Fix the ACR builder network; runtime mirrors are applied only after installation |
| Build succeeds but pull is denied | Not logged in, or wrong namespace | `podman login`; check the full image reference |
| Build rule does not trigger | GitHub authorization or branch mismatch | Re-authorize GitHub; check the branch |
| Image runs as the wrong architecture | ACR built `linux/amd64` but the host is ARM | Use an amd64 host, or an ACR Enterprise multi-arch build |

Exact console labels and feature availability vary by ACR edition and region.
If a control described here is missing, use the equivalent build feature in
your console or the local build fallback.
