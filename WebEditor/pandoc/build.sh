#!/bin/sh
# Writes the pandoc page and pandoc.wasm to the folder $1. Vite builds the
# worker into the same folder first, with vite.pandoc.config.js.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
mkdir -p "$out"
cp "$here/index.html" "$here/converter.js" "$out/"
sh "$here/wasm.sh" "$out/pandoc.wasm"
