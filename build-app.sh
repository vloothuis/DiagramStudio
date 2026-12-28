#!/bin/bash
# Builds Diagram Studio.app. Pass --install to also copy it to /Applications
# and make it the default editor for Markdown, PlantUML and Mermaid files.
# Pass --debug to build "Diagram Studio Debug.app" from a debug build instead.
# Only a debug build has the debug control server; see README.md.
# Pass --app-store to leave out pandoc, which is under the GPL, and with it
# Word and OpenDocument export. The app is then named "... App Store.app",
# and SwiftPM builds it in .build/app-store with the APP_STORE condition.
set -euo pipefail
cd "$(dirname "$0")"
arch="${DIAGRAM_ARCH:-$(uname -m)}"
case "$arch" in
  arm64|x86_64) ;;
  *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac
install=false
configuration=release
appStore=false
for argument in "$@"; do
  case "$argument" in
    --install) install=true ;;
    --debug) configuration=debug ;;
    --app-store) appStore=true ;;
    *) echo "Unknown option $argument" >&2; exit 1 ;;
  esac
done
if $install && { [[ "$configuration" == debug ]] || $appStore; }; then
  echo "Install a release build without --debug and --app-store." >&2
  exit 1
fi
app="Diagram Studio"
[[ "$configuration" == debug ]] && app="$app Debug"
$appStore && app="$app App Store"
app="$app.app"
buildPath=.build
if $appStore; then
  buildPath=.build/app-store
  swift build --arch "$arch" -c "$configuration" --scratch-path "$buildPath" -Xswiftc -DAPP_STORE
else
  # pandoc.wasm is not in git. The script takes it from the pinned
  # pandoc-wasm package and checks its digest.
  sh WebEditor/pandoc/wasm.sh Sources/DiagramStudioCore/Resources/Pandoc/pandoc.wasm
  swift build --arch "$arch" -c "$configuration"
fi
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/Info.plist"
# Replace rather than overwrite: writing over a binary macOS has already run
# invalidates its cached code signature, and the app is killed at launch.
rm -f "$app/Contents/MacOS/DiagramStudio"
cp $buildPath/$configuration/DiagramStudio "$app/Contents/MacOS/DiagramStudio"
mkdir -p "$app/Contents/Resources"
rm -rf "$app/Contents/Resources/DiagramStudio_DiagramStudio.bundle" "$app/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle"
cp -R $buildPath/$configuration/DiagramStudio_DiagramStudioCore.bundle "$app/Contents/Resources/"
if $appStore; then
  rm -rf "$app/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle/Contents/Resources/Pandoc"
fi

# Graphviz dot for the native PlantUML engine, which runs only on Apple
# Silicon and not in the App Store build. Scripts/build-graphviz.sh builds
# it from pinned source once and keeps it in a shared cache folder.
rm -rf "$app/Contents/Helpers"
if ! $appStore && [[ "$arch" == arm64 ]]; then
  dot="$(Scripts/build-graphviz.sh)"
  mkdir -p "$app/Contents/Helpers"
  cp "$dot" "$app/Contents/Helpers/dot"
fi
# Vale for Scripts > Checks. Scripts/build-vale.sh takes the pinned release
# and checks its SHA-256. The App Store build runs no checkers, because they
# need posix_spawn outside the App Sandbox, so it leaves Vale out.
if ! $appStore; then
  vale="$(Scripts/build-vale.sh)"
  mkdir -p "$app/Contents/Helpers"
  cp "$vale" "$app/Contents/Helpers/vale"
fi

# The diagramstudio tool for coding agents, and the skill that tells them how
# to use it; see docs/agent-handoff-design.md. The App Store build runs in the
# App Sandbox, which keeps the tool out of the app's socket, so it leaves both out.
rm -rf "$app/Contents/Resources/Agent"
if ! $appStore; then
  mkdir -p "$app/Contents/Helpers"
  cp $buildPath/$configuration/DiagramStudioCLI "$app/Contents/Helpers/diagramstudio"
  cp -R Resources/Agent "$app/Contents/Resources/Agent"
fi

# The Quick Look extension, with the resources it uses: the Mermaid and
# PlantUML renderers and the Markdown renderer. The app's notices cover it.
appex="$app/Contents/PlugIns/DiagramStudioQuickLook.appex"
rm -rf "$appex"
mkdir -p "$appex/Contents/MacOS" "$appex/Contents/Resources"
cp Resources/QuickLook/Info.plist "$appex/Contents/Info.plist"
cp $buildPath/$configuration/DiagramStudioQuickLook "$appex/Contents/MacOS/DiagramStudioQuickLook"
bundle="$appex/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle"
cp -R $buildPath/$configuration/DiagramStudio_DiagramStudioCore.bundle "$bundle"
rm -rf "$bundle/Contents/Resources/Milkdown" "$bundle/Contents/Resources/Preview" "$bundle/Contents/Resources/Notices" \
  "$bundle/Contents/Resources/Pandoc" "$bundle/Contents/Resources/Scripts" "$bundle/Contents/Resources/Vale" "$bundle/Contents/Resources/Assistant"

# The Spotlight import extension. It only reads text, so it needs none of
# the resources.
spotlight="$app/Contents/PlugIns/DiagramStudioSpotlight.appex"
rm -rf "$spotlight"
mkdir -p "$spotlight/Contents/MacOS"
cp Resources/Spotlight/Info.plist "$spotlight/Contents/Info.plist"
cp $buildPath/$configuration/DiagramStudioSpotlight "$spotlight/Contents/MacOS/DiagramStudioSpotlight"

iconset="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$iconset"
trap 'rm -rf "$(dirname "$iconset")"' EXIT
# WebKit renders each size from the SVG source, offscreen. Sizes of 32 px
# and less come from a simplified variant that stays sharp.
swiftc -O Scripts/render-icon.swift -o "$(dirname "$iconset")/render-icon"
"$(dirname "$iconset")/render-icon" Resources/AppIcon-small.svg \
  "$iconset/icon_16x16.png" 16 "$iconset/icon_16x16@2x.png" 32 "$iconset/icon_32x32.png" 32
"$(dirname "$iconset")/render-icon" Resources/AppIcon.svg \
  "$iconset/icon_32x32@2x.png" 64 "$iconset/icon_128x128.png" 128 "$iconset/icon_128x128@2x.png" 256 \
  "$iconset/icon_256x256.png" 256 "$iconset/icon_256x256@2x.png" 512 "$iconset/icon_512x512.png" 512 \
  "$iconset/icon_512x512@2x.png" 1024
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
# macOS 26 draws the icon from the Icon Composer icon, Resources/AppIcon.icon,
# also in its dark, tinted and clear appearances. Its layers come from the
# groups of AppIcon.svg. actool compiles it into Assets.car, and
# CFBundleIconName in Info.plist names it. Earlier versions of macOS show
# AppIcon.icns from CFBundleIconFile; the script keeps its own, so actool's
# copy is left out. actool comes with Xcode 26 and later; without it the app
# has only AppIcon.icns, which macOS 26 tints by itself.
rm -f "$app/Contents/Resources/Assets.car"
if xcrun --find actool > /dev/null 2>&1; then
  iconDocument="$(dirname "$iconset")/AppIcon.icon"
  cp -R Resources/AppIcon.icon "$iconDocument"
  rm -rf "$iconDocument/Assets"
  swiftc -O Scripts/make-icon-layers.swift -o "$(dirname "$iconset")/make-icon-layers"
  "$(dirname "$iconset")/make-icon-layers" Resources/AppIcon.svg "$iconDocument"
  assets="$(dirname "$iconset")/assets"
  mkdir -p "$assets"
  xcrun actool "$iconDocument" --compile "$assets" --platform macosx --target-device mac \
    --minimum-deployment-target 14.0 --app-icon AppIcon --output-partial-info-plist "$assets/Info.plist" \
    --errors --warnings > "$assets/results.plist"
  cp "$assets/Assets.car" "$app/Contents/Resources/Assets.car"
else
  echo "actool not found: the app gets no dark, tinted or clear icon for macOS 26." >&2
fi
# The About panel shows Credits.rtf from the app's resources. Its link opens
# Diagram Studio > Acknowledgements through the app's URL scheme.
cp Resources/Credits.rtf "$app/Contents/Resources/Credits.rtf"

# The Help book. Help > Diagram Studio Help opens it through the
# CFBundleHelpBook keys in Info.plist. The Help menu's search finds its
# topics through the Spotlight index that hiutil builds from the pages.
help="$app/Contents/Resources/DiagramStudio.help"
rm -rf "$help"
cp -R Resources/DiagramStudio.help "$help"
pages="$help/Contents/Resources/en.lproj"
hiutil -I corespotlight -C -a -s en -f "$(dirname "$iconset")/DiagramStudio.cshelpindex" "$pages"
mv "$(dirname "$iconset")/DiagramStudio.cshelpindex" "$pages/DiagramStudio.cshelpindex"

# The localised text. SwiftPM leaves String Catalogs out of an executable's
# bundle, so the script compiles them to .strings and .stringsdict files in
# the app's .lproj folders: Localizable for the app's text, InfoPlist for the
# document kinds and the copyright line, and ServicesMenu for the Services
# items. The Quick Look extension gets Localizable too. A debug build also
# gets the pseudo-language en-XA; see README.md.
strings="$(dirname "$iconset")/strings"
mkdir -p "$strings"
rm -rf "$app/Contents/Resources/"*.lproj "$appex/Contents/Resources/"*.lproj
mkdir -p "$app/Contents/Resources/en.lproj" "$appex/Contents/Resources/en.lproj"
catalogs=Resources
if [[ "$configuration" == debug ]]; then
  swiftc -O Scripts/pseudo-localize.swift -o "$strings/pseudo-localize"
  for table in Localizable InfoPlist ServicesMenu; do
    "$strings/pseudo-localize" "Resources/$table.xcstrings" "$strings/$table.xcstrings"
  done
  catalogs="$strings"
fi
for table in Localizable InfoPlist ServicesMenu; do
  xcrun xcstringstool compile "$catalogs/$table.xcstrings" --output-directory "$app/Contents/Resources"
done
xcrun xcstringstool compile "$catalogs/Localizable.xcstrings" --output-directory "$appex/Contents/Resources"

# The app and its extensions share the same
# version and build number. GitHub Actions supplies the run number.
# The About panel shows them as "Version 0.1.0 (1)".
version="0.1.0"
build="${DIAGRAM_BUILD:-1}"
for plist in "$app/Contents/Info.plist" "$appex/Contents/Info.plist" "$spotlight/Contents/Info.plist" "$help/Contents/Info.plist"; do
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
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identifier.debug.spotlight" "$spotlight/Contents/Info.plist"
  # The Help book too, so Help Viewer keeps the two books apart.
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identifier.debug.help" "$help/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleHelpBookName $identifier.debug.help" "$app/Contents/Info.plist"
  # The Services menu names the debug build's items apart from the app's.
  services="$(/usr/libexec/PlistBuddy -c "Print :NSServices" "$app/Contents/Info.plist" | grep -c "NSMessage")"
  for ((index = 0; index < services; index++)); do
    title="$(/usr/libexec/PlistBuddy -c "Print :NSServices:$index:NSMenuItem:default" "$app/Contents/Info.plist")"
    /usr/libexec/PlistBuddy -c "Set :NSServices:$index:NSMenuItem:default $title (Debug)" "$app/Contents/Info.plist"
    # Their translations are found by the new titles.
    for menu in "$app/Contents/Resources/"*.lproj/ServicesMenu.strings; do
      [[ -f "$menu" ]] || continue
      translation="$(plutil -extract "$title" raw "$menu")"
      plutil -remove "$title" "$menu"
      plutil -insert "$title (Debug)" -string "$translation (Debug)" "$menu"
    done
  done
  # The debug build's URL scheme opens its own Acknowledgements window.
  /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLName $identifier.debug" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 diagramstudio-debug" "$app/Contents/Info.plist"
  sed -i '' 's|diagramstudio://|diagramstudio-debug://|g' "$app/Contents/Resources/Credits.rtf"
  entitlements="$(dirname "$iconset")/QuickLook.entitlements"
  sed "s/$identifier/$identifier.debug/g" Resources/QuickLook/QuickLook.entitlements >"$entitlements"
fi

# The Shortcuts actions. Xcode runs appintentsmetadataprocessor to write
# Metadata.appintents, which tells Shortcuts about the app's App Intents;
# SwiftPM does not. Swift Build, SwiftPM's build engine, already makes the
# compiler write the constant values of the intents to .swiftconstvalues
# files, so the script passes those to the processor.
if ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
  echo "The App Intents metadata needs Xcode. Install Xcode and select it with xcode-select." >&2
  exit 1
fi
buildDirectory=Release
[[ "$configuration" == debug ]] && buildDirectory=Debug
objects="$buildPath/out/Intermediates.noindex/DiagramStudio.build/$buildDirectory/DiagramStudio-p.build/Objects-normal/$arch"
sourceList="$objects/DiagramStudio.SwiftFileList"
constantList="$(dirname "$iconset")/constvalues.txt"
# A whole-module build writes one file; other builds write one per source file.
if [[ -f "$objects/DiagramStudio-primary.swiftconstvalues" && "$configuration" == release ]]; then
  echo "$PWD/$objects/DiagramStudio-primary.swiftconstvalues" >"$constantList"
else
  while read -r source; do
    constants="$objects/$(basename "$source" .swift).swiftconstvalues"
    if [[ -f "$constants" ]]; then echo "$PWD/$constants"; fi
  done <"$sourceList" >"$constantList"
fi
if [[ ! -f "$sourceList" || ! -s "$constantList" ]]; then
  echo "No .swiftconstvalues files in $objects. Build with SwiftPM's default build system, Swift Build." >&2
  exit 1
fi
minimum="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$app/Contents/Info.plist")"
rm -rf "$app/Contents/Resources/Metadata.appintents"
xcrun appintentsmetadataprocessor --output "$app/Contents/Resources" \
  --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" \
  --module-name DiagramStudio --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
  --platform-family macOS --deployment-target "$minimum" --target-triple "$arch-apple-macos$minimum" \
  --bundle-identifier "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")" \
  --binary-file "$app/Contents/MacOS/DiagramStudio" \
  --source-file-list "$sourceList" --swift-const-vals-list "$constantList" \
  --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization 2>&1 \
  | grep -v "Starting appintentsmetadataprocessor\|Writing Metadata.appintents\|Metadata root:" >&2 || true
if [[ ! -f "$app/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]; then
  echo "appintentsmetadataprocessor did not write Metadata.appintents." >&2
  exit 1
fi

# Quick Look and Spotlight run only extensions in the App Sandbox, which an
# ad-hoc signature allows. Shortcuts does not: it runs App Intents only for an
# app signed by a team. So the build signs with SIGNING_IDENTITY, or else the
# first Apple Development or Developer ID identity in the keychain, and signs
# ad hoc only when there is none. The app is signed last, so its signature
# covers the extension. codesign rejects Finder info and other extended
# attributes, which Finder and file providers can leave on the bundle.
identity="${SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(Developer ID Application|Apple Development): .*/\1/p' | head -1)"
fi
if [[ -z "$identity" ]]; then
  identity=-
  echo "No signing identity found; signing ad hoc. Shortcuts actions will not run." >&2
fi
/usr/bin/xattr -cr "$app"
for helper in dot vale diagramstudio; do
  if [[ -f "$app/Contents/Helpers/$helper" ]]; then
    codesign --force --sign "$identity" "$app/Contents/Helpers/$helper"
  fi
done
codesign --force --sign "$identity" "$bundle"
codesign --force --sign "$identity" --entitlements "$entitlements" "$appex"
codesign --force --sign "$identity" --entitlements Resources/Spotlight/Spotlight.entitlements "$spotlight"
codesign --force --sign "$identity" "$app"
Scripts/check-quicklook-extension.sh "$app"
Scripts/check-spotlight-extension.sh "$app"
Scripts/check-help-book.sh "$app"
if $appStore && [[ -n "$(find "$app" -iname '*pandoc*' -print -quit)" ]]; then
  echo "$app contains pandoc files." >&2
  exit 1
fi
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
