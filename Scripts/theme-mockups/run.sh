#!/bin/sh
# Renders the theme mockups with the app's bundled PlantUML and Mermaid
# engines in hidden web views, and writes a gallery page.
# Usage: Scripts/theme-mockups/run.sh [output folder]
# Needs node and swiftc. Nothing comes to the foreground.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
out=${1:-$repo/.ignored/theme-mockups}
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
mkdir -p "$out"
rm -rf "$out/renders" "$out/themes"
swiftc -O -o "$build/render" "$here/render.swift"
node "$here/build.mjs" jobs "$out"
nice "$build/render" "$repo/Sources/DiagramStudioCore/Resources" "$out/jobs.json" "$out" > "$out/render.log"
grep -v '^ok' "$out/render.log" || true
node "$here/build.mjs" gallery "$out"
rm -f "$out/jobs.json"
