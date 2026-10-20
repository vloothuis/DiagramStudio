#!/bin/bash
# Fails if the committed Milkdown bundle differs from a fresh build of WebEditor.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
npm --prefix WebEditor ci
(cd WebEditor && npx vite build --outDir "$out" --emptyOutDir)
cp WebEditor/index.html "$out/index.html"
if ! diff -r "$out" Sources/DiagramStudio/Resources/Milkdown; then
  echo "The Milkdown bundle is out of date. Run ./build-web-editor.sh and commit the result." >&2
  exit 1
fi
echo "The Milkdown bundle matches WebEditor."
