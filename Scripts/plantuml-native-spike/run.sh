#!/bin/sh
# Spike: the whole measurement. Downloads the native image (fetch.sh), runs
# the security probes with and without the sandbox, then times the sandboxed
# native process and the app's worker engine one after the other, so both
# run at a similar load average. See docs/plantuml-native-sandbox-spike.md.
# Usage: run.sh <new scratch dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
scratch=$1
mkdir -p "$scratch"
exe=$("$here/fetch.sh" "$scratch/download")
profile="$here/plantuml-native.sb"
out="$scratch/out"
canary="$repo/.build/puml-canary"   # a folder in the home folder, ignored by git
uptime
python3 -I "$here/native_spike.py" security "$exe" "$profile" "$out/security-sandbox" "$canary"
python3 -I "$here/native_spike.py" security "$exe" none "$out/security-control" "$canary"
python3 -I "$here/native_spike.py" cold "$exe" 7 none "$profile"
python3 -I "$here/native_spike.py" bench "$exe" "$profile" "$here/cases.txt" "$repo/Examples/Getting Started.md" "$out/native"
"$here/worker-bench.sh" "$scratch/worker" "$out/worker"
uptime
