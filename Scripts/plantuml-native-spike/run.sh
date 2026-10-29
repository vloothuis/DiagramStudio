#!/bin/sh
# Spike: the whole measurement. Downloads the native image (fetch.sh) and
# builds the bundled Graphviz dot (build-graphviz.sh). Runs the profile's
# own probes, then the security probes with and without the sandbox, then
# times the sandboxed native process and the app's worker engine one after
# the other, so both run at a similar load average. See
# docs/plantuml-native-sandbox-spike.md.
# Usage: run.sh <new scratch dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
scratch=$1
mkdir -p "$scratch"
exe=$("$here/fetch.sh" "$scratch/download")
dot=$("$repo/Scripts/build-graphviz.sh")
profile="$repo/Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb"
out="$scratch/out"
canary="$repo/.build/puml-canary"   # a folder in the home folder, ignored by git
uptime
python3 -I "$here/native_spike.py" profile "$profile" "$dot" "$out/profile" "$canary"
python3 -I "$here/native_spike.py" security "$exe" "$profile" "$out/security-sandbox" "$canary" --dot "$dot"
python3 -I "$here/native_spike.py" security "$exe" none "$out/security-control" "$canary" --dot "$dot"
python3 -I "$here/native_spike.py" cold "$exe" 7 none "$profile" --dot "$dot"
python3 -I "$here/native_spike.py" bench "$exe" "$profile" "$here/cases.txt" "$repo/Examples/Getting Started.md" "$out/native" --dot "$dot"
"$here/worker-bench.sh" "$scratch/worker" "$out/worker"
uptime
