#!/bin/bash
# Spike: builds plantuml-rs-render, a small program that renders one diagram
# with plantuml.rs (https://github.com/vgerbot-libraries/plantuml.rs, MIT), a
# young Rust rewrite of PlantUML. It is for layout-compare.sh only; the app
# does not use it.
#
# plantuml.rs has no release, no crate and no command line program. So this
# script downloads the source archive of one pinned commit, checks its
# SHA-256, and builds plantuml_rs_render.rs against its plantuml-engine crate
# with `cargo install --locked --root` into a cache folder, with the
# project's own Cargo.lock. It runs no scripts from the download;
# plantuml-engine and its workspace crates have no build scripts.
#
# The cache is shared by all worktrees, because a build takes some minutes:
# by default .ignored/plantuml-rs-build in the main checkout, or
# PLANTUML_RS_BUILD_DIR. A second run with the same pin prints the cached path.
#
# Usage: build-plantuml-rs.sh
# Prints the path of plantuml-rs-render. Exits with status 3 and a message if
# cargo is not installed.
set -euo pipefail

commit=0c8effa21a5c253d1770572dd64a9b43ff1ce948   # main on 20 October 2026
sha256=55aa657c6e5d98258459fff83f5f2930474d1dd1c1cadec7131d0159acbc382b
url="https://codeload.github.com/vgerbot-libraries/plantuml.rs/tar.gz/$commit"
jobs=${PLANTUML_RS_JOBS:-2}

here=$(cd "$(dirname "$0")" && pwd)
if [[ -z "${PLANTUML_RS_BUILD_DIR:-}" ]]; then
  common=$(cd "$here/.." && cd "$(git rev-parse --git-common-dir)" && pwd)
  PLANTUML_RS_BUILD_DIR="$(dirname "$common")/.ignored/plantuml-rs-build"
fi
cache=$PLANTUML_RS_BUILD_DIR
wrapper_sum=$(shasum -a 256 "$here/plantuml_rs_render.rs" | cut -c1-12)
root="$cache/root-${commit:0:12}-$wrapper_sum"
exe="$root/bin/plantuml-rs-render"
if [[ -x "$exe" ]]; then echo "$exe"; exit 0; fi

if ! command -v cargo >/dev/null; then
  echo "cargo is not installed; install Rust (https://rustup.rs) to build plantuml.rs" >&2
  exit 3
fi

src="$cache/src-${commit:0:12}"
if [[ ! -f "$src/Cargo.lock" ]]; then
  rm -rf "$src" "$src.tar.gz"
  mkdir -p "$src"
  curl -fsSL "$url" -o "$src.tar.gz"
  actual=$(shasum -a 256 "$src.tar.gz" | cut -d' ' -f1)
  if [[ "$actual" != "$sha256" ]]; then
    echo "SHA-256 mismatch: $actual != $sha256" >&2; rm -rf "$src" "$src.tar.gz"; exit 1
  fi
  tar -xzf "$src.tar.gz" -C "$src" --strip-components 1
  rm "$src.tar.gz"
fi

# A crate outside the project's workspace, with the project's lock file, so
# the dependencies have the versions the project tested.
crate="$cache/wrapper"
rm -rf "$crate"
mkdir -p "$crate/src"
cp "$here/plantuml_rs_render.rs" "$crate/src/main.rs"
cp "$src/Cargo.lock" "$crate/Cargo.lock"
cat > "$crate/Cargo.toml" <<EOF
[package]
name = "plantuml-rs-render"
version = "0.1.0"
edition = "2021"
publish = false

[dependencies]
plantuml-engine = { path = "$src/crates/plantuml-engine" }

[workspace]
EOF
echo "building plantuml.rs ${commit:0:12} (a few minutes)" >&2
# fetch adds this crate to the lock file and drops what it does not use;
# the other versions stay as the project locked them.
cargo fetch --quiet --manifest-path "$crate/Cargo.toml" >&2
CARGO_TARGET_DIR="$cache/target" cargo install --quiet --locked --root "$root" --path "$crate" -j "$jobs" >&2
echo "$exe"
