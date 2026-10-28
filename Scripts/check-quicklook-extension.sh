#!/bin/bash
# Checks the Quick Look extension in a built app: its Info.plist keys, its
# sandbox entitlements, its signature and the resources it needs. build-app.sh
# runs it after each build. Prints what is wrong and exits with status 1.
set -uo pipefail
app="${1:-Diagram Studio.app}"
appex="$app/Contents/PlugIns/DiagramStudioQuickLook.appex"
plist="$appex/Contents/Info.plist"
failures=0
fail() { echo "Quick Look extension: $1" >&2; failures=$((failures + 1)); }
value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }
expect() { [[ "$(value "$1" "$2")" == "$3" ]] || fail "$2 in $(basename "$1") is not $3"; }

[[ -f "$plist" ]] || { fail "$appex is missing"; exit 1; }
[[ -x "$appex/Contents/MacOS/DiagramStudioQuickLook" ]] || fail "the executable is missing"
app_id="$(value "$app/Contents/Info.plist" CFBundleIdentifier)"
expect "$plist" CFBundleIdentifier "$app_id.quicklook"
expect "$plist" CFBundlePackageType "XPC!"
expect "$plist" CFBundleExecutable DiagramStudioQuickLook
expect "$plist" CFBundleVersion "$(value "$app/Contents/Info.plist" CFBundleVersion)"
expect "$plist" NSExtension:NSExtensionPointIdentifier com.apple.quicklook.preview
expect "$plist" NSExtension:NSExtensionPrincipalClass PreviewProvider
expect "$plist" NSExtension:NSExtensionAttributes:QLIsDataBasedPreview true
types="$(value "$plist" NSExtension:NSExtensionAttributes:QLSupportedContentTypes)"
for type in com.plantuml.source org.mermaid-js.mermaid net.daringfireball.markdown; do
  grep -qx "    $type" <<<"$types" || fail "QLSupportedContentTypes does not list $type"
done

temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
entitlements="$temporary/entitlements"
codesign -d --entitlements - --xml "$appex" >"$entitlements" 2>/dev/null || fail "the extension is not signed"
expect "$entitlements" com.apple.security.app-sandbox true
expect "$entitlements" com.apple.security.network.client true
expect "$entitlements" com.apple.security.temporary-exception.shared-preference.read-only:0 "$app_id"
expect "$entitlements" com.apple.security.temporary-exception.files.home-relative-path.read-only:0 "/Library/Caches/$app_id/renders/"
codesign --verify --strict "$appex" 2>/dev/null || fail "the extension's signature is not valid"
codesign --verify --strict "$app" 2>/dev/null || fail "the app's signature is not valid"

resources="$appex/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle/Contents/Resources"
for file in Mermaid/index.html Mermaid/mermaid.min.js Mermaid/purify.min.js Mermaid/renderer.js PlantUML/index.html PlantUML/plantuml.js PlantUML/viz-global.js PlantUML/renderer.js PlantUML/worker.js PlantUML/worker-dom.js Document/document-html.js Themes/softPastel.puml Themes/softPastel.mermaid.json; do
  [[ -f "$resources/$file" ]] || fail "$file is missing"
done
# The extension's texts, such as its error messages.
[[ -f "$appex/Contents/Resources/en.lproj/Localizable.strings" ]] || fail "en.lproj/Localizable.strings is missing"

exit $((failures > 0))
