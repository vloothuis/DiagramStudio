#!/bin/bash
# Builds the Graphviz `dot` that the app bundles for the native PlantUML
# engine. PlantUML runs it as `dot -Tsvg`, with the graph on standard input.
#
# The build is minimal: only the dot and neato layouts and the core output
# formats (SVG among them), linked statically into one arm64 program. It
# leaves out cairo, pango, gd, X11, Quartz, the language bindings and all
# other optional plugins. It links only libraries of macOS itself: expat
# for HTML-like labels, which PlantUML uses, zlib, libc++ and libSystem.
#
# The source tarball is pinned by version and SHA-256. The result goes to a
# cache folder shared by all worktrees, because a build takes some minutes:
# by default .ignored/graphviz-build in the main checkout, or
# GRAPHVIZ_BUILD_DIR. A second run with the same pin prints the cached path.
#
# Usage: Scripts/build-graphviz.sh
# Prints the path of the built dot.
set -euo pipefail

version=16.1.0
sha256=0f661718f3e5268dc3bad0fb53ab646605d26db70f4080799aff1dc2f61783c3
url="https://gitlab.com/api/v4/projects/4207231/packages/generic/graphviz-releases/$version/graphviz-$version.tar.xz"
# The app's deployment target, as in Package.swift.
minimum=14.0
jobs=${GRAPHVIZ_JOBS:-2}

here=$(cd "$(dirname "$0")" && pwd)
if [[ -z "${GRAPHVIZ_BUILD_DIR:-}" ]]; then
  common=$(cd "$here/.." && cd "$(git rev-parse --git-common-dir)" && pwd)
  GRAPHVIZ_BUILD_DIR="$(dirname "$common")/.ignored/graphviz-build"
fi
cache=$GRAPHVIZ_BUILD_DIR
out="$cache/dot-$version-arm64"

# The options of this script, so a change to them builds again.
options=(
  --enable-static --disable-shared --disable-ltdl --disable-debug --disable-man-pdfs
  --disable-swig --disable-sharp --disable-d --disable-go --disable-guile --disable-java
  --disable-javascript --disable-lua --disable-perl --disable-php --disable-python
  --disable-python3 --disable-r --disable-ruby --disable-tcl
  --without-x --without-devil --without-webp --without-poppler --without-rsvg
  --without-ghostscript --without-pangocairo --without-lasi --without-freetype2
  --without-gdk --without-gdk-pixbuf --without-gtk --without-gtkgl --without-gtkglext
  --without-gts --without-ann --without-glade --without-qt --without-quartz
  --without-gdiplus --without-libgd --without-glut --without-smyrna --without-aalib
  --without-sfdp --without-digcola --without-ipsepcola
  --with-expat --with-ortho
)
stamp="$version $sha256 $minimum ${options[*]}"

if [[ -x "$out/dot" && -f "$out/stamp" && "$(cat "$out/stamp")" == "$stamp" ]]; then
  echo "$out/dot"
  exit 0
fi

mkdir -p "$cache/src"
tarball="$cache/src/graphviz-$version.tar.xz"
if [[ ! -f "$tarball" ]] || [[ "$(shasum -a 256 "$tarball" | cut -d' ' -f1)" != "$sha256" ]]; then
  rm -f "$tarball"
  curl -fsSL "$url" -o "$tarball.part"
  mv "$tarball.part" "$tarball"
fi
actual=$(shasum -a 256 "$tarball" | cut -d' ' -f1)
if [[ "$actual" != "$sha256" ]]; then
  echo "SHA-256 mismatch for $tarball: $actual, expected $sha256" >&2
  rm -f "$tarball"
  exit 1
fi

work="$cache/work-$version"
rm -rf "$work"
mkdir -p "$work"
tar -xJf "$tarball" -C "$work"
source="$work/graphviz-$version"

# Only macOS's own libraries: no Homebrew packages through pkg-config or
# the default search paths.
empty="$work/no-pkgconfig"
mkdir -p "$empty"
sdk=$(xcrun --sdk macosx --show-sdk-path)
flags="-arch arm64 -mmacosx-version-min=$minimum -isysroot $sdk -Os"
export PKG_CONFIG_LIBDIR="$empty" PKG_CONFIG_PATH="$empty"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export MACOSX_DEPLOYMENT_TARGET=$minimum
export CC=/usr/bin/clang CXX=/usr/bin/clang++ OBJC=/usr/bin/clang
export CFLAGS="$flags" CXXFLAGS="$flags" OBJCFLAGS="$flags" LDFLAGS="-arch arm64 -mmacosx-version-min=$minimum -isysroot $sdk -Wl,-dead_strip"
unset CPPFLAGS LIBS

cd "$source"
# The release tarball has the generated parsers, so bison and flex are not
# needed. Their timestamps must stay newer than the grammars.
touch lib/cgraph/grammar.c lib/cgraph/grammar.h lib/cgraph/scan.c lib/common/htmlparse.c lib/common/htmlparse.h \
  lib/expr/exparse.c lib/expr/exparse.h cmd/tools/gmlparse.c cmd/tools/gmlparse.h cmd/tools/gmlscan.c 2>/dev/null || true
./configure --prefix="$work/prefix" "${options[@]}" >"$work/configure.log" 2>&1 \
  || { tail -40 "$work/configure.log" >&2; exit 1; }
# The libraries and plugins that dot_static links, then dot_static itself.
make -j"$jobs" -C lib >"$work/make.log" 2>&1 || { tail -40 "$work/make.log" >&2; exit 1; }
for plugin in core dot_layout neato_layout kitty vt; do
  make -j"$jobs" -C "plugin/$plugin" >>"$work/make.log" 2>&1 || { tail -40 "$work/make.log" >&2; exit 1; }
done
make -j"$jobs" -C cmd/dot dot_static >>"$work/make.log" 2>&1 || { tail -40 "$work/make.log" >&2; exit 1; }

rm -rf "$out"
mkdir -p "$out"
cp cmd/dot/dot_static "$out/dot"
strip -x "$out/dot"
# Graphviz's licence goes into the app's notices.
cp COPYING "$out/COPYING"
echo "$stamp" >"$out/stamp"
cd "$cache"
rm -rf "$work"

# Checks: the program runs, renders SVG, and links only system libraries.
"$out/dot" -V >&2
echo 'digraph { a -> b }' | "$out/dot" -Tsvg | grep -q '<svg' || { echo "The built dot does not render SVG." >&2; exit 1; }
if otool -L "$out/dot" | tail -n +2 | grep -v -E '^\s+(/usr/lib/|/System/Library/)'; then
  echo "The built dot links libraries outside macOS." >&2
  exit 1
fi
echo "$out/dot"
