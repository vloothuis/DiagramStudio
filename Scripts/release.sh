#!/bin/bash
# Direct distribution only. Build locally or sign the CI runner's clean bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
arch="${DIAGRAM_ARCH:-$(uname -m)}"
identity="Developer ID Application: Adaptive Constant B.V. (5Y4UFLX8L2)"
NOTARY_PROFILE="${NOTARY_PROFILE:-adaptive-constant}"
APP="Diagram Studio.app"
if ! security find-identity -v -p codesigning | grep -F "\"$identity\"" >/dev/null; then
  echo "Missing signing identity with private key: $identity" >&2
  exit 1
fi
if [[ ${1:-} != --prebuilt ]]; then
  SIGNING_IDENTITY=- ./build-app.sh
fi
version=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
NAME="DiagramStudio-$version-$arch.dmg"
mkdir -p dist
DMG="dist/$NAME"
contents="$APP/Contents"
quick="$contents/PlugIns/DiagramStudioQuickLook.appex"
spot="$contents/PlugIns/DiagramStudioSpotlight.appex"
helpers=(vale diagramstudio)
if [[ "$arch" == arm64 ]]; then helpers+=(dot); fi
for binary in "$contents/MacOS/DiagramStudio" "$quick/Contents/MacOS/DiagramStudioQuickLook" \
              "$spot/Contents/MacOS/DiagramStudioSpotlight"; do
  lipo "$binary" -verify_arch "$arch"
done
sign() {
  codesign --force --timestamp --options runtime --sign "$identity" "$@"
}
for helper in "${helpers[@]}"; do
  binary="$contents/Helpers/$helper"
  lipo "$binary" -verify_arch "$arch"
  sign "$binary"
done
sign "$quick/Contents/Resources/DiagramStudio_DiagramStudioCore.bundle"
sign --entitlements Resources/QuickLook/QuickLook.entitlements "$quick"
sign --entitlements Resources/Spotlight/Spotlight.entitlements "$spot"
sign "$APP"
Scripts/check-quicklook-extension.sh "$APP"
Scripts/check-spotlight-extension.sh "$APP"
codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[subject.OU] = "5Y4UFLX8L2" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
auth=(--keychain-profile "$NOTARY_PROFILE")
if [[ -n ${NOTARY_KEYCHAIN:-} ]]; then auth+=(--keychain "$NOTARY_KEYCHAIN"); fi
notarize() {
  local result="$tmp/submission.json"
  xcrun notarytool submit "$1" "${auth[@]}" --wait --output-format json > "$result"
  cat "$result"
  if [[ $(plutil -extract status raw "$result") != Accepted ]]; then
    xcrun notarytool log "$(plutil -extract id raw "$result")" "${auth[@]}" || true
    exit 1
  fi
  xcrun stapler staple "$2"
  xcrun stapler validate "$2"
}

ditto -c -k --keepParent "$APP" "$tmp/DiagramStudio.zip"
notarize "$tmp/DiagramStudio.zip" "$APP"
spctl --assess --type execute --verbose "$APP"

mkdir "$tmp/stage"
ditto "$APP" "$tmp/stage/Diagram Studio.app"
ln -s /Applications "$tmp/stage/Applications"
hdiutil create -volname "Diagram Studio" -srcfolder "$tmp/stage" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$identity" "$DMG"
notarize "$DMG" "$DMG"
codesign --verify --strict "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
(cd dist && shasum -a 256 "$NAME" | tee "$NAME.sha256")
