#!/bin/bash
# Checks the Spotlight import extension in a built app: its Info.plist keys,
# its sandbox entitlement and its signature. build-app.sh runs it after each
# build. Prints what is wrong and exits with status 1.
set -uo pipefail
app="${1:-Diagram Studio.app}"
appex="$app/Contents/PlugIns/DiagramStudioSpotlight.appex"
plist="$appex/Contents/Info.plist"
failures=0
fail() { echo "Spotlight extension: $1" >&2; failures=$((failures + 1)); }
value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }
expect() { [[ "$(value "$1" "$2")" == "$3" ]] || fail "$2 in $(basename "$1") is not $3"; }

[[ -f "$plist" ]] || { fail "$appex is missing"; exit 1; }
[[ -x "$appex/Contents/MacOS/DiagramStudioSpotlight" ]] || fail "the executable is missing"
app_id="$(value "$app/Contents/Info.plist" CFBundleIdentifier)"
expect "$plist" CFBundleIdentifier "$app_id.spotlight"
expect "$plist" CFBundlePackageType "XPC!"
expect "$plist" CFBundleExecutable DiagramStudioSpotlight
expect "$plist" CFBundleVersion "$(value "$app/Contents/Info.plist" CFBundleVersion)"
expect "$plist" NSExtension:NSExtensionPointIdentifier com.apple.spotlight.import
expect "$plist" NSExtension:NSExtensionPrincipalClass ImportExtension
types="$(value "$plist" NSExtension:NSExtensionAttributes:CSSupportedContentTypes)"
for type in com.plantuml.source org.mermaid-js.mermaid net.daringfireball.markdown; do
  grep -qx "    $type" <<<"$types" || fail "CSSupportedContentTypes does not list $type"
done

temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
entitlements="$temporary/entitlements"
codesign -d --entitlements - --xml "$appex" >"$entitlements" 2>/dev/null || fail "the extension is not signed"
expect "$entitlements" com.apple.security.app-sandbox true
# The extension reads only the file that Spotlight passes.
for key in com.apple.security.network.client com.apple.security.temporary-exception.files.home-relative-path.read-only; do
  value "$entitlements" "$key" >/dev/null && fail "the extension has the entitlement $key"
done
codesign --verify --strict "$appex" 2>/dev/null || fail "the extension's signature is not valid"
codesign --verify --strict "$app" 2>/dev/null || fail "the app's signature is not valid"

exit $((failures > 0))
