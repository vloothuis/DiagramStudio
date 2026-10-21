#!/bin/bash
# Sends one command to the debug control server of a running debug build and
# prints the JSON reply. It reads the port and the token from the file in
# DIAGRAMSTUDIO_DEBUG_PORT_FILE: the port on the first line, the token on the
# second. Exits with status 1 when the command fails.
#
#   Scripts/debug-client.sh windows
#   Scripts/debug-client.sh type '{"text": "Hello"}'
#   Scripts/debug-client.sh perform-menu '{"path": ["Edit", "Undo"]}'
set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <command> [json-body]" >&2
  exit 2
fi
file="${DIAGRAMSTUDIO_DEBUG_PORT_FILE:-}"
if [[ -z "$file" || ! -s "$file" ]]; then
  echo "Set DIAGRAMSTUDIO_DEBUG_PORT_FILE to the port file of a running debug build." >&2
  exit 2
fi
{ read -r port; read -r token; } <"$file"
body="${2:-}"
[[ -n "$body" ]] || body='{}'
# The token reaches curl through a pipe, so it does not show in the process
# list.
if ! reply="$(curl --silent --show-error --fail-with-body --max-time 30 \
  -H @<(printf 'Authorization: Bearer %s\n' "$token") \
  -H 'Content-Type: application/json' --data "$body" "http://127.0.0.1:$port/$1")"; then
  echo "$reply" >&2
  exit 1
fi
echo "$reply"
