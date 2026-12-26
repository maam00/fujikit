#!/bin/bash
# Build the app, ZIP and drag-to-install disk image. No Apple submission by default.
set -euo pipefail
cd "$(dirname "$0")"
identity="${DARKROOM_SIGN_IDENTITY:-}"
notarize="${DARKROOM_NOTARIZE:-0}"
profile="${DARKROOM_NOTARY_PROFILE:-}"
if [[ "$notarize" != 0 && "$notarize" != 1 ]]; then
  echo "DARKROOM_NOTARIZE must be 0 or 1." >&2
  exit 2
fi
if [[ "$notarize" == 1 && ( -z "$identity" || -z "$profile" ) ]]; then
  echo "Notarization requires a Developer ID Application signing identity and a notarytool keychain profile." >&2
  exit 2
fi
if [[ -n "$identity" && "$identity" != "Developer ID Application: "* ]]; then
  echo "Use the full Developer ID Application certificate name for DARKROOM_SIGN_IDENTITY." >&2
  exit 2
fi
if [[ "$notarize" == 1 ]]; then
  status="Developer ID signed and notarized by Apple."
elif [[ -n "$identity" ]]; then
  status="Preview. Developer ID signed without Apple notarization. macOS may block this download."
else
  status="Preview. Ad hoc signed without Developer ID or Apple notarization. macOS may block this download."
fi
if [[ "$notarize" == 1 ]]; then
  echo "Developer ID signing and Apple notarization requested."
else
  echo "$status"
fi
swift build -c release --product Darkroom -j 4
bin="$(swift build -c release --show-bin-path)"
work="$(mktemp -d "$PWD/.build/app.XXXXXXXX")"
app="$work/FujiKit Darkroom.app"
image="$work/image"
mount="$work/mount"
dmg="$work/FujiKit-Darkroom.dmg"
zip="$work/FujiKit-Darkroom.zip"
mounted=0
cleanup() {
  if [[ "$mounted" == 1 ]]; then
    hdiutil detach "$mount" -quiet || return 1
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

# Apple accepts the app as a ZIP. Staple the bundle itself and then make the public ZIP and DMG.
submit_and_staple() {
  local upload="$1" target="$2"
  xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait --output-format json > "$work/status.json"
  if [[ "$(plutil -extract status raw -o - "$work/status.json")" != Accepted ]]; then
    echo "Apple did not accept this submission. Check notarytool history before retrying." >&2
    exit 1
  fi
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
}

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/Darkroom.iconset" "$image" "$mount"
install -m 755 "$bin/Darkroom" "$app/Contents/MacOS/Darkroom"
xcrun strip -S -x "$app/Contents/MacOS/Darkroom"
cp Info.plist "$app/Contents/"
swift Icon.swift "$work/Darkroom.iconset"
iconutil -c icns "$work/Darkroom.iconset" -o "$app/Contents/Resources/Darkroom.icns"
cp ../../LICENSE ../../THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
cp -R ../../third_party/licenses "$app/Contents/Resources/"
# Include only the eight archive photos named in the reviewable manifest.
mkdir "$app/Contents/Resources/Sample"
(cd Sample && shasum -a 256 -c SHA256SUMS)
while read -r _ photo; do
  [[ "$photo" =~ ^iss[0-9]+e[0-9]+\.jpg$ ]] || exit 1
  install -m 644 "Sample/$photo" "$app/Contents/Resources/Sample/"
done < Sample/SHA256SUMS
install -m 644 Sample/CREDITS.txt "$app/Contents/Resources/Sample/"
plutil -lint "$app/Contents/Info.plist"
if [[ -n "$identity" ]]; then
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
  codesign -dvvv "$app" 2>&1 | grep -F 'Authority=Developer ID Application:'
  codesign -dvvv "$app" 2>&1 | grep -F 'runtime'
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
../../scripts/verify-release-paths.sh "$app"
if [[ "$notarize" == 1 ]]; then
  ditto -c -k --keepParent "$app" "$work/submit.zip"
  submit_and_staple "$work/submit.zip" "$app"
  spctl --assess --type execute "$app"
fi

ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
../../scripts/verify-release-paths.sh "$zip"
ditto -x -k "$zip" "$image"
codesign --verify --strict "$image/FujiKit Darkroom.app"
if [[ "$notarize" == 1 ]]; then xcrun stapler validate "$image/FujiKit Darkroom.app"; fi
ln -s /Applications "$image/Applications"
cp "$app/Contents/Resources/Darkroom.icns" "$image/.VolumeIcon.icns"
SetFile -a C "$image"
cat > "$image/First Launch.txt" <<EOF
FujiKit Darkroom for Mac

1. Drag FujiKit Darkroom onto Applications in this window.
2. Eject the disk image. Open FujiKit Darkroom from Applications.
3. Choose Try a sample shoot to edit eight NASA JPEGs without a camera.
   For your own photos, choose Photo folder, Existing JPEGs, then Make my edition.

Your originals stay in place. Review the exported pictures before sharing.

$status
If the app is blocked, keep your Mac's security settings in place.
See the release notes or build a local copy from source.

https://github.com/maam00/fujikit/tree/main/Apps/Darkroom
EOF
hdiutil create -quiet -format UDZO -fs HFS+ -volname "FujiKit Darkroom" \
  -nospotlight -srcfolder "$image" "$dmg"
if [[ -n "$identity" ]]; then
  codesign --force --timestamp --sign "$identity" --identifier dev.fujikit.darkroom.diskimage "$dmg"
  codesign --verify --strict "$dmg"
fi
if [[ "$notarize" == 1 ]]; then
  submit_and_staple "$dmg" "$dmg"
  spctl --assess --type open --context context:primary-signature "$dmg"
fi
hdiutil verify -quiet "$dmg"
hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$mount" "$dmg"
mounted=1
[[ "$(readlink "$mount/Applications")" == /Applications ]]
cmp "$image/First Launch.txt" "$mount/First Launch.txt"
codesign --verify --strict "$mount/FujiKit Darkroom.app"
cmp "$app/Contents/MacOS/Darkroom" "$mount/FujiKit Darkroom.app/Contents/MacOS/Darkroom"
if [[ "$notarize" == 1 ]]; then xcrun stapler validate "$mount/FujiKit Darkroom.app"; fi
hdiutil detach -quiet "$mount"
mounted=0

# Replace only generated outputs after both containers pass verification. Never merge old resources.
if [[ -e ".build/FujiKit Darkroom.app" ]]; then mv ".build/FujiKit Darkroom.app" "$work/previous.app"; fi
mv "$app" ".build/FujiKit Darkroom.app"
mv -f "$zip" "$dmg" .build/
(
  cd .build
  for file in FujiKit-Darkroom.{dmg,zip}; do
    shasum -a 256 "$file" > "$file.sha256"
    shasum -a 256 -c "$file.sha256"
  done
)
echo "Built .build/FujiKit Darkroom.app, ZIP and DMG. $status"
