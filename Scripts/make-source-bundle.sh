#!/bin/bash
# Writes the source code of the copyleft components that the direct build of
# Diagram Studio contains in object code form to dist/source:
# - pandoc (GPL-2.0-or-later), which the app contains as pandoc.wasm, with the
#   pandoc-wasm package that the app takes it from and the build instructions;
# - Graphviz (EPL-1.0), which Viz.js compiles to WebAssembly in viz-global.js;
# - elkjs and the Eclipse Layout Kernel (EPL-2.0), which mermaid.min.js contains.
# Each download must match its SHA-256 digest below. Publish the folder at the
# address in "sourceURL" in WebEditor/notices/components.json, which the
# Acknowledgements window names. The script publishes nothing itself.
# When a component changes version, update its line here and in the notices.
set -euo pipefail
cd "$(dirname "$0")/.."
out=dist/source
cache=dist/cache
mkdir -p "$cache"

# Folder, file name, URL and SHA-256 digest of each download. GitHub archives
# are named by commit, so they do not change when a tag moves.
downloads=(
  "pandoc pandoc-3.10.tar.gz https://hackage.haskell.org/package/pandoc-3.10/pandoc-3.10.tar.gz 9c6af03b81a6f6d4669a21635ed31888759a81b999c64856601730c2ea4ad304"
  "pandoc pandoc-3.10-repository.tar.gz https://github.com/jgm/pandoc/archive/9376458c26d25d222e5a898ede254ebb2f47ffbe.tar.gz 92b493041c34cdf856ebf3570d7314114a43d103aaf53b526ffa664f1ec975ed"
  "pandoc pandoc-wasm-1.1.0.tar.gz https://github.com/pandoc/pandoc-wasm/archive/8955473ea57f4b9c3f5a6b3c3c9d2564e411deed.tar.gz 74cd6e69d2a2dbe5856bab359462670dcae159e75da557ad101644eb8e9738e7"
  "graphviz graphviz-14.1.1.tar.xz https://gitlab.com/api/v4/projects/4207231/packages/generic/graphviz-releases/14.1.1/graphviz-14.1.1.tar.xz a786db0c32a5b96e1b7c06b0bcfffe901cba601a6de2d5f365e9132ac88d36b1"
  "graphviz graphviz-16.1.0.tar.xz https://gitlab.com/api/v4/projects/4207231/packages/generic/graphviz-releases/16.1.0/graphviz-16.1.0.tar.xz 0f661718f3e5268dc3bad0fb53ab646605d26db70f4080799aff1dc2f61783c3"
  "elkjs elkjs-0.9.3.tar.gz https://github.com/kieler/elkjs/archive/a8304cf79fde75bc2ab1a89d28320f53f8637436.tar.gz 850418c89dd35dbd94ea0100a7becbc09d320c153fda4c4ea4a88c67e12121a9"
  "elkjs elk-0.9.1.tar.gz https://github.com/eclipse-elk/elk/archive/62d5909f96fad541bc101ad52dabaece6b7eab7e.tar.gz 51212e3edb105296e2ec8e288e6097d3fc124d25af98a5a64f09655aa1fca842"
)

rm -rf "$out"
for entry in "${downloads[@]}"; do
  read -r folder name url digest <<<"$entry"
  if ! echo "$digest  $cache/$name" | shasum -a 256 -c -s 2>/dev/null; then
    curl -sSfL -o "$cache/$name.download" "$url"
    mv "$cache/$name.download" "$cache/$name"
  fi
  if ! echo "$digest  $cache/$name" | shasum -a 256 -c -s; then
    rm -f "$cache/$name"
    echo "$name does not match its digest in $0." >&2
    exit 1
  fi
  mkdir -p "$out/$folder"
  cp "$cache/$name" "$out/$folder/"
done

source_url="$(plutil -extract sourceURL raw -o - WebEditor/notices/components.json)"
wasm_digest="$(grep -v '^#' WebEditor/pandoc/pandoc.wasm.sha256 | awk '{ print $1 }')"

cat >"$out/README.md" <<EOF
# Source code for Diagram Studio

The direct build of Diagram Studio contains these components in object code
form. This folder has their source code, as their licences ask. It is
published at $source_url.

- pandoc 3.10 (GNU General Public License, version 2 or later), in
  \`pandoc\`. See \`pandoc/BUILD.md\`.
- Graphviz 14.1.1 (Eclipse Public License 1.0), in \`graphviz\`. Viz.js 3.24.0
  compiles it to WebAssembly in \`viz-global.js\` of the \`@plantuml/core\`
  package. The Viz.js build scripts are at https://github.com/mdaines/viz-js.
- Graphviz 16.1.0 (Eclipse Public License 1.0), in \`graphviz\`. The \`dot\`
  program in \`Contents/Helpers\` of the app on Apple Silicon is built from
  it with \`graphviz/build-graphviz.sh\`.
- elkjs 0.9.3 and the Eclipse Layout Kernel 0.9.1 (Eclipse Public License
  2.0), in \`elkjs\`. Mermaid includes elkjs in \`mermaid.min.js\`. The elkjs
  build expects the ELK source next to it; see its README.

The App Store build of Diagram Studio does not contain pandoc.
EOF

cat >"$out/pandoc/BUILD.md" <<EOF
# pandoc in Diagram Studio

Diagram Studio exports Word and OpenDocument files with pandoc 3.10. The app
contains the official WebAssembly build of pandoc, \`pandoc.wasm\`, unchanged,
with the SHA-256 digest

    $wasm_digest

It is in \`Contents/Resources/DiagramStudio_DiagramStudioCore.bundle/Contents/Resources/Pandoc/\`
of the app. It is the same file as \`pandoc/pandoc.wasm\` in
\`pandoc-3.10.wasm.zip\` of the pandoc 3.10 release,
https://github.com/jgm/pandoc/releases/tag/3.10, and as \`src/pandoc.wasm\`
in the npm package \`pandoc-wasm\` 1.1.0, which the app takes it from.

## Files

- \`pandoc-3.10.tar.gz\`: the source of the pandoc library, as on Hackage.
- \`pandoc-3.10-repository.tar.gz\`: the pandoc repository at the tag 3.10,
  commit 9376458c26d25d222e5a898ede254ebb2f47ffbe. It also has \`pandoc-cli\`,
  \`pandoc-lua-engine\`, \`cabal.project\` with the WebAssembly settings, and
  the patches in \`wasm/patches\`.
- \`pandoc-wasm-1.1.0.tar.gz\`: the pandoc-wasm repository at the tag v1.1.0,
  commit 8955473ea57f4b9c3f5a6b3c3c9d2564e411deed. Its JavaScript is under
  the MIT License.

## Build pandoc.wasm

1. Install ghc-wasm-meta, https://gitlab.haskell.org/haskell-wasm/ghc-wasm-meta.
   It provides \`wasm32-wasi-ghc\`, \`wasm32-wasi-cabal\` and \`wasm-opt\`.
   pandoc 3.10 builds with the GHC 9.14 WebAssembly backend.
2. Unpack \`pandoc-3.10-repository.tar.gz\` and run \`make pandoc.wasm\` in it.
   This runs \`wasm32-wasi-cabal build pandoc-cli\` and \`wasm-opt -Oz\`.
   cabal downloads the Haskell libraries that pandoc uses from Hackage, and
   the libraries in the \`source-repository-package\` sections of
   \`cabal.project\`, which it patches with \`wasm/patches\`.

A build is not expected to be identical byte for byte to the release.

## Use a changed pandoc.wasm

Replace \`pandoc.wasm\` in the folder above with your build, and sign the app
again, for example with \`codesign --force --sign - "Diagram Studio.app"\`.
Diagram Studio's build script checks the digest of the file it bundles, in
\`WebEditor/pandoc/pandoc.wasm.sha256\`.

The app loads \`pandoc.wasm\` with \`src/core.js\` of pandoc-wasm and the
\`@bjorn3/browser_wasi_shim\` package (MIT or Apache 2.0), which it bundles in
\`Pandoc/worker.js\`.
EOF

# The script that builds the bundled dot from graphviz-16.1.0.tar.xz.
cp Scripts/build-graphviz.sh "$out/graphviz/"

(cd "$out" && find . -type f ! -name SHA256SUMS | sort | xargs shasum -a 256 >SHA256SUMS)
echo "Wrote $out. Publish it at $source_url."
