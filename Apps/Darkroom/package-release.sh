#!/bin/bash
# Produces versioned app artifacts in an explicit output directory. Never publishes.
set -euo pipefail
if [[ $# != 2 || ! "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "Usage: Apps/Darkroom/package-release.sh vMAJOR.MINOR.PATCH OUTPUT_DIRECTORY" >&2
  exit 2
fi
version="$1"
here="$(cd "$(dirname "$0")" && pwd -P)"
actual="$(plutil -extract CFBundleShortVersionString raw -o - "$here/Info.plist")"
if [[ "${version%%-*}" != "v$actual" ]]; then
  echo "Release tag does not match the Darkroom app version $actual." >&2
  exit 1
fi
arch="$(uname -m)"
if [[ "$arch" != arm64 ]]; then
  echo "Build public Darkroom releases on an Apple silicon Mac." >&2
  exit 1
fi
mkdir -p "$2"
dist="$(cd "$2" && pwd -P)"
base="FujiKit-Darkroom-$version-macos-$arch"
"$here/build.sh"
lipo -verify_arch "$arch" "$here/.build/FujiKit Darkroom.app/Contents/MacOS/Darkroom"
cd "$dist"
for ext in dmg zip; do
  file="$base.$ext"
  cp "$here/.build/FujiKit-Darkroom.$ext" "$file"
  shasum -a 256 "$file" > "$file.sha256"
  shasum -a 256 -c "$file.sha256"
done
