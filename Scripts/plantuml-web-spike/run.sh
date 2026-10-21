#!/bin/sh
# Spike: compares @plantuml/core in a hidden WKWebView with the native engine.
# Usage: run.sh <extracted npm package dir> <stdlib bundle dir> <native plantuml> [scratch dir]
# The package and stdlib bundles are downloaded data; this script only copies
# them. See docs/plantuml-in-browser-spike.md.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
package=$1; stdlib=$2; native=$3; scratch=${4:-/tmp/puml-spike/run}
rm -rf "$scratch"; mkdir -p "$scratch/web" "$scratch/out"
cp "$here/index.html" "$here/probe.js" "$here/renderer.js" "$scratch/web/"
for f in plantuml.js viz-global.js themes.js emoji.js openiconic.js; do cp "$package/$f" "$scratch/web/"; done
cp "$stdlib"/*.min.js "$scratch/web/"
swiftc -O -package-name DiagramStudio -o "$scratch/spike" "$here/main.swift" \
  "$repo/Sources/DiagramStudioCore/SVGSanitizer.swift" "$repo/Sources/DiagramStudioCore/DiagramRendering.swift" "$repo/Sources/DiagramStudioCore/RenderCache.swift"
"$scratch/spike" "$scratch/web" "$here/cases.txt" "$repo/Examples/Getting Started.md" "$scratch/out" "$native"
