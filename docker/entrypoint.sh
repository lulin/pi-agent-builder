#!/usr/bin/env bash
# Container entrypoint: prepare persistent directories, then either run the
# command supplied by the caller or start pi-web-ui (the default entry point).
set -euo pipefail

export HOME="${HOME:-/data/home}"
export PI_CODING_AGENT_DIR="${PI_CODING_AGENT_DIR:-/data/pi-agent}"
export PI_WEB_DATA_DIR="${PI_WEB_DATA_DIR:-/data/pi-web}"
export PI_WEB_CWD="${PI_WEB_CWD:-/workspace}"

for dir in "$HOME" "$PI_CODING_AGENT_DIR" "$PI_WEB_DATA_DIR" "$PI_WEB_CWD"; do
  mkdir -p "$dir"
done

if [ "$#" -gt 0 ]; then
  exec "$@"
fi

exec pi-web-ui \
  --no-browser \
  --host "${PI_WEB_HOST:-127.0.0.1}" \
  --port "${PI_WEB_PORT:-8787}" \
  --cwd "$PI_WEB_CWD" \
  --data-dir "$PI_WEB_DATA_DIR"
