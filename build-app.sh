#!/bin/bash
# Builds Diagram Studio.app. Pass --install to also copy it to /Applications
# and make it the default editor for Markdown, PlantUML and Mermaid files.
set -euo pipefail
cd "$(dirname "$0")"
install=false
[[ "${1:-}" == "--install" ]] && install=true
swift build -c release
app="Diagram Studio.app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/Info.plist"
# Replace rather than overwrite: writing over a binary macOS has already run
# invalidates its cached code signature, and the app is killed at launch.
rm -f "$app/Contents/MacOS/DiagramStudio"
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

# Calendar version: the release date, plus the build time for the build number.
# The About panel shows them as "Version 2026.10.20 (2026.10.20.1432)".
version="$(date +%Y.%m.%d)"
build="$version.$(date +%H%M)"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$app/Contents/Info.plist"
echo "Built $app $version ($build)"

if $install; then
  target="/Applications/$app"
  if pgrep -f "$target/Contents/MacOS/" >/dev/null; then
    echo "Quit the installed Diagram Studio before installing." >&2
    exit 1
  fi
  rm -rf "$target"
  ditto "$app" "$target"
  # Register the installed copy so Launch Services reads its document types.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target"
  swift Scripts/set-default-editor.swift "$target" net.daringfireball.markdown com.plantuml.source org.mermaid-js.mermaid
  echo "Installed $target"
fi
