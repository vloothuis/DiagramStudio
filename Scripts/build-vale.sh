#!/bin/bash
# Gets the Vale program that the app bundles for its checks. Vale is a prose
# linter under the MIT licence: https://vale.sh. The app runs it with the
# document on standard input; see Sources/DiagramStudio/ValeChecker.swift.
#
# The script takes the official release binary for the Mac's architecture,
# pinned by version and by the SHA-256 of the release archive, rather than
# building Vale from source. The release binary is the one that every Vale
# user runs, and its checksum is published with the release, so the pin is
# easy to check. A build from source would need the Go toolchain and about
# 60 modules from the network, and would differ from the release with each
# Go version. build-app.sh signs the binary again with the app's identity.
#
# The binary goes to a cache folder shared by all worktrees: by default
# .ignored/vale-build in the main checkout, or VALE_BUILD_DIR. A second run
# with the same pin prints the cached path.
#
# Usage: Scripts/build-vale.sh
# Prints the path of the vale program.
set -euo pipefail

arch="${DIAGRAM_ARCH:-$(uname -m)}"
version=3.25.1
case "$arch" in
  arm64) architecture=arm64; sha256=fbcaa68d9b9e229b9c8dc918f209e93572ce943039700b7e04a423ff12f684cd ;;
  x86_64) architecture=64-bit; sha256=e27097e84a812d45546de8d6a4ffa75538cab39c96f79b153b601240f8cefaf9 ;;
  *) echo "No Vale release for $arch." >&2; exit 1 ;;
esac
archive="vale_${version}_macOS_${architecture}.tar.gz"
url="https://github.com/vale-cli/vale/releases/download/v$version/$archive"

here=$(cd "$(dirname "$0")" && pwd)
if [[ -z "${VALE_BUILD_DIR:-}" ]]; then
  common=$(cd "$here/.." && cd "$(git rev-parse --git-common-dir)" && pwd)
  VALE_BUILD_DIR="$(dirname "$common")/.ignored/vale-build"
fi
cache=$VALE_BUILD_DIR
out="$cache/vale-$version-$arch"
stamp="$version $sha256"

if [[ -x "$out/vale" && -f "$out/stamp" && "$(cat "$out/stamp")" == "$stamp" ]]; then
  echo "$out/vale"
  exit 0
fi

mkdir -p "$cache/src"
download="$cache/src/$archive"
if [[ ! -f "$download" ]] || [[ "$(shasum -a 256 "$download" | cut -d' ' -f1)" != "$sha256" ]]; then
  rm -f "$download"
  curl -fsSL "$url" -o "$download.part"
  mv "$download.part" "$download"
fi
actual=$(shasum -a 256 "$download" | cut -d' ' -f1)
if [[ "$actual" != "$sha256" ]]; then
  echo "SHA-256 mismatch for $download: $actual, expected $sha256" >&2
  rm -f "$download"
  exit 1
fi

# The archive is untrusted until checked, so it is unpacked into an empty
# folder, and only the program and the licence are kept.
work="$cache/work-$version"
rm -rf "$work"
mkdir -p "$work"
tar -xzf "$download" -C "$work" vale LICENSE
rm -rf "$out"
mkdir -p "$out"
mv "$work/vale" "$out/vale"
mv "$work/LICENSE" "$out/LICENSE"
chmod 755 "$out/vale"
rm -rf "$work"

# Checks: the program is the pinned version and links only libraries of
# macOS itself.
lipo "$out/vale" -verify_arch "$arch"
if [[ "$arch" == "$(uname -m)" ]]; then
  reported=$("$out/vale" --version)
  if [[ "$reported" != "vale version $version" ]]; then
    echo "The Vale program reports '$reported', expected version $version." >&2
    exit 1
  fi
fi
if otool -L "$out/vale" | tail -n +2 | grep -v -E '^\s+(/usr/lib/|/System/Library/)'; then
  echo "The Vale program links libraries outside macOS." >&2
  exit 1
fi
echo "$stamp" >"$out/stamp"
echo "$out/vale"
