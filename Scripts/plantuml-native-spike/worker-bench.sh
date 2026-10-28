#!/bin/sh
# Spike: builds worker_bench.swift with the app's PlantUML engine sources and
# runs it on the same cases as native_spike.py. Nothing in the app changes.
# Usage: worker-bench.sh <scratch dir> <outdir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
scratch=$1; out=$2
core="$repo/Sources/DiagramStudioCore"
mkdir -p "$scratch/resources"
rm -rf "$scratch/resources/PlantUML"
cp -R "$core/Resources/PlantUML" "$scratch/resources/PlantUML"
# Pattern, a small regular expression wrapper, is at the end of SpotlightMetadata.swift.
{ echo "import Foundation"; sed -n '/^struct Pattern {/,$p' "$core/SpotlightMetadata.swift"; } > "$scratch/Pattern.swift"
# Top-level code must be in a file named main.swift.
cp "$here/worker_bench.swift" "$scratch/main.swift"
swiftc -O -package-name DiagramStudio -o "$scratch/worker-bench" "$scratch/main.swift" \
  "$core/PlantUMLEngine.swift" "$core/PlantUMLFileLoader.swift" "$core/WebPagePolicy.swift" \
  "$core/DiagramRendering.swift" "$core/RenderCache.swift" "$scratch/Pattern.swift"
PLANTUML_RESOURCES="$scratch/resources" "$scratch/worker-bench" "$here/cases.txt" "$repo/Examples/Getting Started.md" "$out"
