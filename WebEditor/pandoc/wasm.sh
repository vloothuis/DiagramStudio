#!/bin/sh
# Writes pandoc.wasm to the file $1. It is the file in the pandoc-wasm
# package that package-lock.json pins, and it must match its digest in
# pandoc.wasm.sha256. The script takes it from node_modules when npm has
# installed the package. Otherwise it downloads the package from the npm
# registry, checks it against its integrity hash in package-lock.json and
# takes the one file from it, so building the app does not need Node. The
# download stays in node_modules/.cache until the next `npm ci`.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
digest=$(grep -v '^#' "$here/pandoc.wasm.sha256" | awk '{ print $1 }')
matches() { [ -f "$1" ] && echo "$digest  $1" | shasum -a 256 -c -s; }
if matches "$out"; then exit 0; fi
wasm="$here/../node_modules/pandoc-wasm/src/pandoc.wasm"
if ! matches "$wasm"; then
  lock="$here/../package-lock.json"
  url=$(plutil -extract 'packages.node_modules/pandoc-wasm.resolved' raw -o - "$lock")
  integrity=$(plutil -extract 'packages.node_modules/pandoc-wasm.integrity' raw -o - "$lock")
  cache="$here/../node_modules/.cache/pandoc-wasm"
  tarball="$cache/$(basename "$url")"
  verified() { [ -f "$tarball" ] && [ "sha512-$(openssl dgst -sha512 -binary "$tarball" | openssl base64 -A)" = "$integrity" ]; }
  if ! verified; then
    mkdir -p "$cache"
    curl -sSfL -o "$tarball.download" "$url"
    mv "$tarball.download" "$tarball"
    if ! verified; then
      rm -f "$tarball"
      echo "$(basename "$url") does not match its integrity hash in package-lock.json." >&2
      exit 1
    fi
  fi
  # Only the one file is taken from the package, which is untrusted data.
  rm -rf "$cache/package"
  tar -xzf "$tarball" -C "$cache" package/src/pandoc.wasm
  wasm="$cache/package/src/pandoc.wasm"
  if ! matches "$wasm"; then
    echo "pandoc.wasm does not match its digest in pandoc.wasm.sha256." >&2
    exit 1
  fi
fi
mkdir -p "$(dirname "$out")"
cp "$wasm" "$out.partial"
mv "$out.partial" "$out"
