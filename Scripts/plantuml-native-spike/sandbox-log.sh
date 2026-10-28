#!/bin/sh
# Spike: prints the sandbox reports for plantuml since a time, counted by
# operation and path. Used to find the minimum the profile must allow.
# Usage: sandbox-log.sh '<YYYY-MM-DD HH:MM:SS>' [raw log file]
set -eu
since=$1; raw=${2:-/dev/null}
log show --style compact --info --debug --start "$since" --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "plantuml("' > "${raw}.tmp" 2>&1 || true
[ "$raw" != /dev/null ] && mv "${raw}.tmp" "$raw" || { raw="${raw}.tmp"; }
grep -o -E 'plantuml\([0-9]+\) (allow|deny)(\([0-9]+\))? .*' "$raw" | sed -E 's/plantuml\([0-9]+\) //' | sort | uniq -c | sort -rn
