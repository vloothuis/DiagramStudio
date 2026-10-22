#!/bin/bash
# Renders the app icon in each appearance of macOS 26 to PNG files, for
# review: Default, Dark, TintedLight, TintedDark, ClearLight and ClearDark,
# from the Icon Composer icon, and Legacy, the icon that earlier versions
# of macOS show, from AppIcon.svg. It uses ictool from Xcode's Icon Composer.
#
# Usage: Scripts/render-icon-variants.sh <output-folder> [<size>]
# The default size is 512 px.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?Usage: Scripts/render-icon-variants.sh <output-folder> [<size>]}"
size="${2:-512}"
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ ! -x "$ictool" ]]; then
  echo "ictool not found; it comes with Icon Composer in Xcode 26 or later." >&2
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$output"
swiftc -O Scripts/make-icon-layers.swift -o "$work/make-icon-layers"
cp -R Resources/AppIcon.icon "$work/AppIcon.icon"
rm -rf "$work/AppIcon.icon/Assets"
"$work/make-icon-layers" Resources/AppIcon.svg "$work/AppIcon.icon"
for rendition in Default Dark TintedLight TintedDark ClearLight ClearDark; do
  "$ictool" "$work/AppIcon.icon" --export-image --output-file "$output/AppIcon-$rendition.png" \
    --platform macOS --rendition "$rendition" --width "$size" --height "$size" --scale 1
done
swiftc -O Scripts/render-icon.swift -o "$work/render-icon"
"$work/render-icon" Resources/AppIcon.svg "$output/AppIcon-Legacy.png" "$size"
ls "$output"
