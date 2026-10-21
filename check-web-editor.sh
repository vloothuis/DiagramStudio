#!/bin/bash
# Fails if the committed Milkdown bundle or Mermaid renderer differs from a
# fresh build of WebEditor.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
npm --prefix WebEditor ci
(cd WebEditor && npx vite build --outDir "$out/Milkdown" --emptyOutDir)
cp WebEditor/index.html "$out/Milkdown/index.html"
mkdir -p "$out/Mermaid"
cp WebEditor/mermaid/index.html WebEditor/mermaid/renderer.js WebEditor/node_modules/mermaid/dist/mermaid.min.js "$out/Mermaid/"
for part in Milkdown Mermaid; do
  if ! diff -r "$out/$part" "Sources/DiagramStudio/Resources/$part"; then
    echo "The $part bundle is out of date. Run ./build-web-editor.sh and commit the result." >&2
    exit 1
  fi
done
echo "The Milkdown bundle and Mermaid renderer match WebEditor."
