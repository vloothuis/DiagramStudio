#!/bin/sh
# Writes the PlantUML renderer folder to $1: the page, the engine from the
# @plantuml/core package that npm installed, and the standard library
# bundles in stdlib.sha256. The bundles come from the gh-pages branch of
# github.com/plantuml/plantuml at one commit. Each must match its digest.
# Downloads stay in node_modules/.cache until the next `npm ci`.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
commit=eaec4533ed9192075869cace851e9189d928f36f
base="https://raw.githubusercontent.com/plantuml/plantuml/$commit/js-plantuml"
package="$here/../node_modules/@plantuml/core"
cache="$here/../node_modules/.cache/plantuml-stdlib"
rm -rf "$out"
mkdir -p "$out" "$cache"
cp "$here/index.html" "$here/renderer.js" "$here/worker.js" "$here/worker-dom.js" "$out/"
for file in plantuml.js viz-global.js themes.js emoji.js openiconic.js; do
  cp "$package/$file" "$out/"
done
grep -v '^#' "$here/stdlib.sha256" | while read -r digest name; do
  if ! echo "$digest  $cache/$name" | shasum -a 256 -c -s 2>/dev/null; then
    curl -sSfL -o "$cache/$name.download" "$base/$name"
    mv "$cache/$name.download" "$cache/$name"
  fi
  if ! echo "$digest  $cache/$name" | shasum -a 256 -c -s; then
    rm -f "$cache/$name"
    echo "$name does not match its digest in stdlib.sha256." >&2
    exit 1
  fi
  cp "$cache/$name" "$out/"
done
