#!/bin/sh
# Renders a cases file (### name, then the source) with the app's engines
# and draws them side by side: the browser engine (the app's worker, with
# Graphviz in wasm), and the sandboxed native image with the app's own
# Graphviz dot, as the app runs it. With --smetana it adds the sandboxed
# native image without dot, which then uses Smetana, for reference.
# Usage: layout-compare.sh <plantuml> <cases.txt> <outdir> [theme, default softPastel] [--smetana]
# Writes <outdir>/svg/{browser,native,smetana}/<name>.svg (or .txt with the
# error) and <outdir>/png/<name>.png. Scripts/build-graphviz.sh builds dot,
# or takes it from its cache. See docs/plantuml-native-sandbox-spike.md.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
exe=$1; cases=$2; out=$3; theme=${4:-softPastel}
smetana=false
[ "${5:-}" = --smetana ] && smetana=true
themefile=none
[ "$theme" = classic ] || themefile="$repo/Sources/DiagramStudioCore/Resources/Themes/$theme.puml"
profile="$repo/Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb"
dot=$("$repo/Scripts/build-graphviz.sh")
build="$repo/.build/layout-compare"
mkdir -p "$build" "$out/svg"
"$here/worker-bench.sh" "$build/worker" "$out/svg/browser" "$cases" "$theme"
python3 -I "$here/native_spike.py" render "$exe" "$profile" "$cases" "$out/svg/native" "$themefile" --dot "$dot"
$smetana && python3 -I "$here/native_spike.py" render "$exe" "$profile" "$cases" "$out/svg/smetana" "$themefile"
swiftc -O "$here/compare.swift" -o "$build/compare"
names=$(sed -n 's/^### //p' "$cases")
if $smetana; then
  # shellcheck disable=SC2086
  "$build/compare" "$out/png" "Browser (Graphviz wasm)=$out/svg/browser" "Native with bundled dot=$out/svg/native" "Native with Smetana=$out/svg/smetana" -- $names
else
  # shellcheck disable=SC2086
  "$build/compare" "$out/png" "Browser (Graphviz wasm)=$out/svg/browser" "Native with bundled dot=$out/svg/native" -- $names
fi
