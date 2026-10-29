#!/bin/sh
# Spike: renders a cases file (### name, then the source) with three engines
# and draws them side by side: the app's worker (Graphviz in wasm), the
# sandboxed native image (Smetana), and the native image without the
# sandbox, which uses Homebrew's dot if /opt/homebrew/bin/dot exists.
# Usage: layout-compare.sh <plantuml> <cases.txt> <outdir> [theme, default softPastel]
# Writes <outdir>/svg/{browser,smetana,dot}/<name>.svg (or .txt with the error)
# and <outdir>/png/<name>.png. See docs/plantuml-native-sandbox-spike.md.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
exe=$1; cases=$2; out=$3; theme=${4:-softPastel}
themefile=none
[ "$theme" = classic ] || themefile="$repo/Sources/DiagramStudioCore/Resources/Themes/$theme.puml"
build="$repo/.build/layout-compare"
mkdir -p "$build" "$out/svg"
"$here/worker-bench.sh" "$build/worker" "$out/svg/browser" "$cases" "$theme"
python3 -I "$here/native_spike.py" render "$exe" "$here/plantuml-native.sb" "$cases" "$out/svg/smetana" "$themefile"
if [ -x /opt/homebrew/bin/dot ]; then
  python3 -I "$here/native_spike.py" render "$exe" none "$cases" "$out/svg/dot" "$themefile"
fi
swiftc -O "$here/compare.swift" -o "$build/compare"
names=$(sed -n 's/^### //p' "$cases")
if [ -x /opt/homebrew/bin/dot ]; then
  # shellcheck disable=SC2086
  "$build/compare" "$out/png" "Browser (Graphviz wasm)=$out/svg/browser" "Native sandboxed (Smetana)=$out/svg/smetana" "Native with Homebrew dot=$out/svg/dot" -- $names
else
  # shellcheck disable=SC2086
  "$build/compare" "$out/png" "Browser (Graphviz wasm)=$out/svg/browser" "Native sandboxed (Smetana)=$out/svg/smetana" -- $names
fi
