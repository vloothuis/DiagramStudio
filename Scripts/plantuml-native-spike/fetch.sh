#!/bin/sh
# Spike: downloads PlantUML's official macOS native image as the app did
# before 8c5ac20 (PlantUMLInstaller): it asks GitHub for a release, takes the
# native-plantuml-macos-arm64-*.zip asset, checks its SHA-256 against the
# digest that GitHub publishes, and unpacks it into a new folder.
# Usage: fetch.sh <new empty folder> [tag, default: latest]
# Prints the path of the plantuml binary. See docs/plantuml-native-sandbox-spike.md.
set -eu
dest=$1; tag=${2:-latest}
[ -e "$dest" ] && { echo "$dest exists; give a new folder" >&2; exit 2; }
mkdir -p "$dest"
if [ "$tag" = latest ]; then api=https://api.github.com/repos/plantuml/plantuml/releases/latest
else api=https://api.github.com/repos/plantuml/plantuml/releases/tags/$tag; fi
curl -fsS -H 'Accept: application/vnd.github+json' "$api" -o "$dest/release.json"
# name, URL and digest of the Apple Silicon asset
set -- $(/usr/bin/python3 -I -c '
import json, sys
release = json.load(open(sys.argv[1]))
for a in release["assets"]:
    if a["name"].startswith("native-plantuml-macos-arm64-") and a["name"].endswith(".zip") and (a.get("digest") or "").startswith("sha256:"):
        print(a["name"], a["browser_download_url"], a["digest"][7:]); break
else:
    sys.exit("no verifiable Apple Silicon asset in this release")
' "$dest/release.json")
name=$1; url=$2; digest=$3
curl -fsSL "$url" -o "$dest/$name"
actual=$(shasum -a 256 "$dest/$name" | cut -d' ' -f1)
if [ "$actual" != "$digest" ]; then echo "SHA-256 mismatch: $actual != $digest" >&2; exit 1; fi
echo "SHA-256 ok: $name $actual" >&2
/usr/bin/unzip -oq "$dest/$name" -d "$dest/engine"
chmod 755 "$dest/engine/plantuml"
echo "$dest/engine/plantuml"
