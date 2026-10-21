#!/bin/bash
# Builds Diagram Studio.app. Pass --install to also copy it to /Applications
# and make it the default editor for Markdown, PlantUML and Mermaid files.
# Pass --debug to build "Diagram Studio Debug.app" from a debug build instead.
# Only a debug build has the debug control server; see README.md.
set -euo pipefail
cd "$(dirname "$0")"
install=false
configuration=release
app="Diagram Studio.app"
for argument in "$@"; do
  case "$argument" in
    --install) install=true ;;
    --debug) configuration=debug; app="Diagram Studio Debug.app" ;;
    *) echo "Unknown option $argument" >&2; exit 1 ;;
  esac
done
if $install && [[ "$configuration" == debug ]]; then
  echo "Install a release build, not a debug build." >&2
  exit 1
fi
swift build -c "$configuration"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/Info.plist"
# Replace rather than overwrite: writing over a binary macOS has already run
# invalidates its cached code signature, and the app is killed at launch.
rm -f "$app/Contents/MacOS/DiagramStudio"
cp .build/$configuration/DiagramStudio "$app/Contents/MacOS/DiagramStudio"
mkdir -p "$app/Contents/Resources"
rm -rf "$app/Contents/Resources/DiagramStudio_DiagramStudio.bundle" "$app/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle"
cp -R .build/$configuration/DiagramStudio_DiagramStudioCore.bundle "$app/Contents/Resources/"

# The Quick Look extension, with the resources it uses: the Mermaid renderer
# and the Markdown renderer.
appex="$app/Contents/PlugIns/DiagramStudioQuickLook.appex"
rm -rf "$appex"
mkdir -p "$appex/Contents/MacOS" "$appex/Contents/Resources"
cp Resources/QuickLook/Info.plist "$appex/Contents/Info.plist"
cp .build/$configuration/DiagramStudioQuickLook "$appex/Contents/MacOS/DiagramStudioQuickLook"
bundle="$appex/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle"
cp -R .build/$configuration/DiagramStudio_DiagramStudioCore.bundle "$bundle"
rm -rf "$bundle/Contents/Resources/Milkdown" "$bundle/Contents/Resources/Preview"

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
# The About panel shows Credits.rtf from the app's resources.
cp Resources/Credits.rtf "$app/Contents/Resources/Credits.rtf"

# The one source of the version. The app and the extension get the same
# version and build number. Raise the build number for each release.
# The About panel shows them as "Version 0.1.0 (1)".
version="0.1.0"
build="1"
for plist in "$app/Contents/Info.plist" "$appex/Contents/Info.plist"; do
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
done

# The debug build has its own bundle identifier, so its settings, caches and
# restored windows stay apart from those of the installed app.
entitlements=Resources/QuickLook/QuickLook.entitlements
if [[ "$configuration" == debug ]]; then
  identifier="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identifier.debug" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identifier.debug.quicklook" "$appex/Contents/Info.plist"
  entitlements="$(dirname "$iconset")/QuickLook.entitlements"
  sed "s/$identifier/$identifier.debug/g" Resources/QuickLook/QuickLook.entitlements >"$entitlements"
fi

# Quick Look runs only extensions in the App Sandbox, which an ad-hoc
# signature allows. The app is signed last, so its signature covers the
# extension. codesign rejects Finder info and other extended attributes,
# which Finder and file providers can leave on the bundle.
/usr/bin/xattr -cr "$app"
codesign --force --sign - "$bundle"
codesign --force --sign - --entitlements "$entitlements" "$appex"
codesign --force --sign - "$app"
Scripts/check-quicklook-extension.sh "$app"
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
