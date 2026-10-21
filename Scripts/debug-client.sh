#!/bin/bash
# Sends one command to the debug control server of a running debug build and
# prints the JSON reply. The port comes from DIAGRAMSTUDIO_DEBUG_PORT, or from
# the file in DIAGRAMSTUDIO_DEBUG_PORT_FILE when that variable is 0 or unset.
# Exits with status 1 when the command fails.
#
#   Scripts/debug-client.sh windows
#   Scripts/debug-client.sh type '{"text": "Hello"}'
#   Scripts/debug-client.sh perform-menu '{"path": ["Edit", "Undo"]}'
set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <command> [json-body]" >&2
  exit 2
fi
port="${DIAGRAMSTUDIO_DEBUG_PORT:-}"
if [[ -z "$port" || "$port" == 0 ]]; then
  file="${DIAGRAMSTUDIO_DEBUG_PORT_FILE:-}"
  if [[ -z "$file" || ! -s "$file" ]]; then
    echo "Set DIAGRAMSTUDIO_DEBUG_PORT or DIAGRAMSTUDIO_DEBUG_PORT_FILE." >&2
    exit 2
  fi
  port="$(tr -d '[:space:]' <"$file")"
fi
body="${2:-}"
[[ -n "$body" ]] || body='{}'
if ! reply="$(curl --silent --show-error --fail-with-body --max-time 30 \
  -H 'Content-Type: application/json' --data "$body" "http://127.0.0.1:$port/$1")"; then
  echo "$reply" >&2
  exit 1
fi
echo "$reply"
