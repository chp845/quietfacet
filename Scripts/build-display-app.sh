#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
swift build -c release --arch arm64 --product QuietFacet
binary_directory=$(swift build -c release --arch arm64 --show-bin-path)
app="$binary_directory/QuietFacet.app"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_directory/QuietFacet" "$app/Contents/MacOS/QuietFacet"
cp Resources/DisplayPanelInfo.plist "$app/Contents/Info.plist"
cp Sources/App/Displays/DisplaySupport.json "$app/Contents/Resources/DisplaySupport.json"
plutil -insert LocalDisplaySupport -json "$(cat Resources/LocalDisplaySupport.json)" "$app/Contents/Info.plist"
Scripts/build-app-icon.sh Resources/QuietFacetIcon.png "$app/Contents/Resources/QuietFacet.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
