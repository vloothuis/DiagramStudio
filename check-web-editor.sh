#!/bin/bash
# Fails if the committed Milkdown bundle, Mermaid renderer, PlantUML renderer,
# pandoc page, document renderer, diagram themes or third-party notices
# differ from a fresh build of WebEditor and Scripts/theme-mockups. The
# notices script also fails when a shipped component has no licence text.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
npm --prefix WebEditor ci
(cd WebEditor && npx vite build --outDir "$out/Milkdown" --emptyOutDir)
cp WebEditor/index.html "$out/Milkdown/index.html"
mkdir -p "$out/Mermaid"
cp WebEditor/mermaid/index.html WebEditor/mermaid/renderer.js WebEditor/node_modules/mermaid/dist/mermaid.min.js WebEditor/node_modules/dompurify/dist/purify.min.js "$out/Mermaid/"
sh WebEditor/plantuml/build.sh "$out/PlantUML"
(cd WebEditor && npx vite build --config vite.pandoc.config.js --outDir "$out/Pandoc" --emptyOutDir)
sh WebEditor/pandoc/build.sh "$out/Pandoc"
(cd WebEditor && npx vite build --config vite.document.config.js --outDir "$out/Document" --emptyOutDir)
cp -R Sources/DiagramStudioCore/Resources/Preview "$out/Preview"
node Scripts/theme-mockups/build.mjs app "$out/Themes" >/dev/null
node WebEditor/notices/build.js "$out"
for part in Milkdown Mermaid PlantUML Pandoc Document Themes Notices; do
  if ! diff -r "$out/$part" "Sources/DiagramStudioCore/Resources/$part"; then
    echo "The $part bundle is out of date. Run ./build-web-editor.sh and commit the result." >&2
    exit 1
  fi
done
echo "The Milkdown bundle, Mermaid renderer, PlantUML renderer, pandoc page, document renderer, diagram themes and notices match WebEditor."
