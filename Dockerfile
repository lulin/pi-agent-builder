# Pi agent base image
#
# This follows the official plain-Docker recipe from
# https://docs.pi.dev/latest/containerization:
#
#   FROM node:24-bookworm-slim
#   RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent
#
# On top of that recipe this image adds the frequently used base tooling:
# Python (copied from the official Python image), uv, pi-web-ui, git/ripgrep,
# a compiler toolchain, and an unprivileged runtime user.
#
# Downstream repositories should build FROM this image and add their own
# tools, Pi extensions, and runtime mirror configuration. They should not
# need to rebuild Pi again.

ARG BASE_IMAGE=node:24-bookworm-slim
ARG PYTHON_IMAGE=python:3.15-slim-bookworm

# Python is copied instead of downloaded by uv at build time. This keeps the
# build independent of GitHub release downloads and gives downstream images a
# stable interpreter at /usr/local.
FROM ${PYTHON_IMAGE} AS python

FROM ${BASE_IMAGE}

ARG DEBIAN_FRONTEND=noninteractive
ARG PI_VERSION=1.10.0
ARG PI_WEB_UI_VERSION=0.122.0
ARG TYPEBOX_VERSION=1.3.27
ARG UV_VERSION=0.13.15
ARG PIP_INDEX_URL=https://pypi.org/simple
ARG NPM_REGISTRY=
ARG APT_MIRROR=
ARG PI_UID=1000
ARG PI_GID=1000

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

LABEL org.opencontainers.image.title="pi-agent" \
      org.opencontainers.image.description="Pi coding agent base layer with Python, uv, and pi-web-ui" \
      org.opencontainers.image.source="https://github.com/lulin/pi-agent-builder"

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false

# Optional Debian mirror for build-time apt access.
# Values: empty (default, deb.debian.org), ustc, tuna.
RUN set -eux; \
    mirror=""; \
    case "${APT_MIRROR}" in \
      "") ;; \
      ustc) mirror="mirrors.ustc.edu.cn" ;; \
      tuna) mirror="mirrors.tuna.tsinghua.edu.cn" ;; \
      *) echo "unknown APT_MIRROR: ${APT_MIRROR} (expected: ustc, tuna or empty)" >&2; exit 1 ;; \
    esac; \
    if [ -n "$mirror" ]; then \
      for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.sources; do \
        [ -f "$f" ] || continue; \
        sed -i "s|deb.debian.org|${mirror}|g; s|security.debian.org|${mirror}|g" "$f"; \
      done; \
      echo "apt mirror: $mirror"; \
    else \
      echo "apt mirror: upstream (deb.debian.org)"; \
    fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      bash \
      build-essential \
      ca-certificates \
      curl \
      git \
      jq \
      less \
      openssh-client \
      procps \
      ripgrep \
      rsync \
      tar \
      tzdata \
      unzip \
      vim-tiny \
      wget \
      xz-utils; \
    rm -rf /var/lib/apt/lists/*

# Optional npm registry. If set, it is written to the global npmrc and applies
# both to the installs below and to runtime npm use.
RUN set -eux; \
    if [ -n "${NPM_REGISTRY}" ]; then \
      npm config set --location=global registry "${NPM_REGISTRY}"; \
      echo "npm registry: ${NPM_REGISTRY}"; \
    else \
      echo "npm registry: upstream (registry.npmjs.org)"; \
    fi; \
    npm config get registry

# Latest stable Python (3.15 at the time of writing), copied from the official
# Python image. Override PYTHON_IMAGE to use 3.14, an ACR mirror, etc.
COPY --from=python /usr/local /usr/local

# uv is installed from PyPI so the build does not depend on GitHub releases.
RUN python3 --version \
 && pip install --no-cache-dir --index-url "${PIP_INDEX_URL}" "uv==${UV_VERSION}" \
 && uv --version

# If a non-default PyPI index was used, persist it as uv's system-wide config
# so later `uv` runs in the container use the same mirror.
RUN set -eux; \
    if [ "${PIP_INDEX_URL}" != "https://pypi.org/simple" ]; then \
      mkdir -p /etc/uv; \
      printf '[[index]]\nurl = "%s"\ndefault = true\n' "${PIP_INDEX_URL}" > /etc/uv/uv.toml; \
      chmod 0644 /etc/uv/uv.toml; \
      echo "uv index: ${PIP_INDEX_URL}"; \
    fi

# Run as an unprivileged user with a fixed UID/GID. pictl maps the host user
# onto this UID with `podman --userns=keep-id:uid=...,gid=...`.
RUN set -eux; \
    if ! getent group "${PI_GID}" >/dev/null; then \
      groupadd --gid "${PI_GID}" pi; \
    fi; \
    if getent passwd "${PI_UID}" >/dev/null; then \
      existing_user="$(getent passwd "${PI_UID}" | cut -d: -f1)"; \
      if [ "${existing_user}" != "pi" ]; then \
        usermod --login pi "${existing_user}"; \
      fi; \
      existing_home="$(getent passwd pi | cut -d: -f6)"; \
      if [ "${existing_home}" = "/home/pi" ]; then \
        usermod --gid "${PI_GID}" pi; \
      else \
        usermod --gid "${PI_GID}" --home /home/pi --move-home pi; \
      fi; \
    else \
      useradd --uid "${PI_UID}" --gid "${PI_GID}" \
              --create-home --home-dir /home/pi --shell /bin/bash pi; \
    fi; \
    mkdir -p /data/home /data/pi-agent /data/pi-web /workspace; \
    chown -R "${PI_UID}:${PI_GID}" /data /workspace /home/pi

# Pi itself, using the official install method. `--ignore-scripts` is exactly
# what docs.pi.dev/latest/containerization recommends.
RUN npm install --global --ignore-scripts \
      "@earendil-works/pi-coding-agent@${PI_VERSION}" \
 && pi --version

# pi-web-ui needs node-pty's install script. Install its peer dependencies
# explicitly so npm does not resolve a different Pi TUI/typebox version.
RUN npm install --global \
      --allow-scripts=node-pty,@google/genai,protobufjs \
      "@earendil-works/pi-tui@${PI_VERSION}" \
      "typebox@${TYPEBOX_VERSION}" \
      "pi-web-ui@${PI_WEB_UI_VERSION}" \
 && npm cache clean --force \
 && pi-web-ui --version

COPY docker/entrypoint.sh /usr/local/bin/pi-entrypoint
RUN chmod 0755 /usr/local/bin/pi-entrypoint

# HOME lives on the persistent /data volume so git/npm/ssh configuration and
# Pi credentials survive container recreation.
ENV HOME=/data/home \
    PI_CODING_AGENT_DIR=/data/pi-agent \
    PI_WEB_DATA_DIR=/data/pi-web \
    PI_WEB_CWD=/workspace \
    PI_WEB_HOST=127.0.0.1 \
    PI_WEB_PORT=8787 \
    LANG=C.UTF-8 \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_PREFERENCE=system \
    PATH=/data/home/.local/bin:/data/home/.cargo/bin:/data/home/.local/go/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin

WORKDIR /workspace
USER pi

EXPOSE 8787
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD curl -s -o /dev/null "http://127.0.0.1:${PI_WEB_PORT:-8787}/" || exit 1

# Default entry point is pi-web-ui, so the container does not exit immediately.
# Pass an argument to run something else, e.g. `podman run ... pi`.
ENTRYPOINT ["/usr/local/bin/pi-entrypoint"]
