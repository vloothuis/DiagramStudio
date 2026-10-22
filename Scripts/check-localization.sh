#!/bin/bash
# Checks that the app's user-facing text is localised. It builds the app with
# the compiler's string extraction, in its own build folder, and then:
#
# 1. reports Swift string literals that look like text for people but do not
#    go through a localising API (see Scripts/check-localization.swift);
# 2. checks that Resources/Localizable.xcstrings has every localised string,
#    and no string that the code no longer uses;
# 3. checks that InfoPlist.xcstrings and ServicesMenu.xcstrings have the
#    document kinds and the Services items of Resources/Info.plist.
#
# Pass --update to add new strings to the catalog and mark the ones that are
# no longer used as stale first, as Xcode does after a build. Prints what is
# wrong and exits with status 1.
set -euo pipefail
cd "$(dirname "$0")/.."
update=false
for argument in "$@"; do
  case "$argument" in
    --update) update=true ;;
    *) echo "Unknown option $argument" >&2; exit 1 ;;
  esac
done
catalog=Resources/Localizable.xcstrings
build=.build/strings
strings="$build/stringsdata"
# The compiler writes the file of each source file it compiles, so the
# folder keeps the files of sources that did not change.
mkdir -p "$strings"
if ! output="$(swift build --scratch-path "$build" -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path \
  -Xswiftc "$PWD/$strings" 2>&1)"; then
  echo "$output" | grep "error:" >&2
  exit 1
fi
# The debug control server and its helpers are only in debug builds.
# Leave out files of sources that no longer exist.
rm -f "$strings"/Debug*.stringsdata
for file in "$strings"/*.stringsdata; do
  source="$(sed -nE 's/^  "source" ?: "(.*)",?$/\1/p' "$file")"
  [[ -f "$source" ]] || rm "$file"
done
sources=()
while IFS= read -r source; do sources+=("$source"); done < <(find Sources -name '*.swift' ! -name 'Debug*' | sort)
stringsdata=()
for file in "$strings"/*.stringsdata; do stringsdata+=(--stringsdata "$file"); done

failures=0
swiftc -O Scripts/check-localization.swift -o "$build/check-localization" 2>/dev/null
"$build/check-localization" "$strings" "${sources[@]}" || failures=$((failures + 1))

if $update; then
  xcrun xcstringstool sync "$catalog" "${stringsdata[@]}"
  echo "Updated $catalog."
else
  # The sync tool names the table after the file, so the copy keeps its name.
  copy="$(mktemp -d)"
  trap 'rm -rf "$copy"' EXIT
  cp "$catalog" "$copy/Localizable.xcstrings"
  xcrun xcstringstool sync "$copy/Localizable.xcstrings" "${stringsdata[@]}"
  if ! cmp -s "$catalog" "$copy/Localizable.xcstrings"; then
    echo "$catalog is out of date. Run $0 --update and review the change:" >&2
    diff <(xcrun xcstringstool print "$catalog" | sort) <(xcrun xcstringstool print "$copy/Localizable.xcstrings" | sort) >&2 || true
    failures=$((failures + 1))
  fi
fi

# Info.plist's document kinds and Services items. Launch Services and the
# Services menu look their translations up by their English text.
keys() { xcrun xcstringstool print "$1"; }
plist() { /usr/libexec/PlistBuddy -c "Print $1" Resources/Info.plist 2>/dev/null | sed -nE "s/^ *$2 = (.*)$/\1/p"; }
while IFS= read -r name; do
  if ! keys Resources/InfoPlist.xcstrings | grep -qxF "$name"; then
    echo "Resources/InfoPlist.xcstrings has no string for the document kind \"$name\"." >&2
    failures=$((failures + 1))
  fi
done < <({ plist :CFBundleDocumentTypes CFBundleTypeName; plist :UTExportedTypeDeclarations UTTypeDescription; plist :UTImportedTypeDeclarations UTTypeDescription; } | sort -u)
while IFS= read -r title; do
  if ! keys Resources/ServicesMenu.xcstrings | grep -qxF "$title"; then
    echo "Resources/ServicesMenu.xcstrings has no string for the Services item \"$title\"." >&2
    failures=$((failures + 1))
  fi
done < <(plist :NSServices default)
if ((failures > 0)); then exit 1; fi
echo "Localisation check passed."
