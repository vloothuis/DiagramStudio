#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
app="Diagram Studio.app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/DiagramStudio "$app/Contents/MacOS/DiagramStudio"
mkdir -p "$app/Contents/Resources"
cp -R .build/release/DiagramStudio_DiagramStudio.bundle "$app/Contents/Resources/"

iconset="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$(dirname "$iconset")"' EXIT
icon="Resources/AppIcon.png"
for size in 16 32 128 256 512; do
  sips -s format png -z "$size" "$size" "$icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -s format png -z "$double" "$double" "$icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
if ! /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile AppIcon' "$app/Contents/Info.plist" 2>/dev/null; then
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$app/Contents/Info.plist"
fi
