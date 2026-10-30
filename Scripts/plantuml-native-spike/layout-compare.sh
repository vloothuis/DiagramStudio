#!/bin/sh
# Renders a cases file (### name, then the source) with the app's engines
# and draws them side by side: the browser engine (the app's worker, with
# Graphviz in wasm), and the sandboxed native image with the app's own
# Graphviz dot, as the app runs it. With --smetana it adds the sandboxed
# native image without dot, which then uses Smetana, for reference. With
# --plantuml-rs it adds plantuml.rs, a Rust rewrite of PlantUML, with its own
# layout; build-plantuml-rs.sh builds it, and without Rust the column is
# left out with a message.
# Usage: layout-compare.sh <plantuml> <cases.txt> <outdir> [theme, default softPastel] [--smetana] [--plantuml-rs]
# Writes <outdir>/svg/{browser,native,smetana,plantuml-rs}/<name>.svg (or
# .txt with the error) and <outdir>/png/<name>.png. Scripts/build-graphviz.sh
# builds dot, or takes it from its cache. See docs/plantuml-native-sandbox-spike.md.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
exe=$1; cases=$2; out=$3; theme=${4:-softPastel}
smetana=false; plantumlrs=false
[ $# -gt 4 ] && shift 4 || shift $#
for flag in "$@"; do
  case $flag in
    --smetana) smetana=true ;;
    --plantuml-rs) plantumlrs=true ;;
    *) echo "unknown option $flag" >&2; exit 2 ;;
  esac
done
themefile=none
[ "$theme" = classic ] || themefile="$repo/Sources/DiagramStudioCore/Resources/Themes/$theme.puml"
profile="$repo/Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb"
dot=$("$repo/Scripts/build-graphviz.sh")
build="$repo/.build/layout-compare"
mkdir -p "$build" "$out/svg"
if $plantumlrs; then
  if rs=$("$here/build-plantuml-rs.sh"); then :; else
    echo "leaving out the plantuml.rs column: it could not be built" >&2; plantumlrs=false
  fi
fi
"$here/worker-bench.sh" "$build/worker" "$out/svg/browser" "$cases" "$theme"
python3 -I "$here/native_spike.py" render "$exe" "$profile" "$cases" "$out/svg/native" "$themefile" --dot "$dot"
$smetana && python3 -I "$here/native_spike.py" render "$exe" "$profile" "$cases" "$out/svg/smetana" "$themefile"
$plantumlrs && python3 -I "$here/native_spike.py" render-each "$rs" "$cases" "$out/svg/plantuml-rs" "$themefile"
swiftc -O "$here/compare.swift" -o "$build/compare"
set -- "Browser (Graphviz wasm)=$out/svg/browser" "Native with bundled dot=$out/svg/native"
$smetana && set -- "$@" "Native with Smetana=$out/svg/smetana"
$plantumlrs && set -- "$@" "plantuml.rs (own layout)=$out/svg/plantuml-rs"
# shellcheck disable=SC2046
"$build/compare" "$out/png" "$@" -- $(sed -n 's/^### //p' "$cases")
