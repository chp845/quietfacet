#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root="$(pwd -P)"
fixture_identifier=local.quietfacet.QuietFacet.CaptureFixture
case "${1:-}" in
    "") output="$root/.build/LiveAcceptance"; name="QuietFacet Capture Verification"
        identifier=local.quietfacet.QuietFacet.CaptureAcceptance; result=capture-results ;;
    --stress) output="$root/.build/StressAcceptance"; name="QuietFacet Capture Stress Verification"
        identifier=local.quietfacet.QuietFacet.CaptureStressAcceptance; result=capture-stress-results ;;
    --global-hotkey) output="$root/.build/CrossAppAcceptance"; name="QuietFacet Cross-App Screenshot Verification"
        identifier=local.quietfacet.QuietFacet.CrossAppAcceptance; result=cross-app-results
        fixture_identifier=local.quietfacet.QuietFacet.CrossAppFixture ;;
    *) printf '%s\n' "Usage: $0 [--stress | --global-hotkey]" >&2; exit 2 ;;
esac
app="$output/$name.app"
fixture="$output/QuietFacet Capture Fixture.app"
report="$output/$result.json"

swift build -c release --arch arm64 --product QuietFacet >&2
binary_directory="$(swift build -c release --arch arm64 --show-bin-path)"
for bundle in "$app" "$fixture"; do
    mkdir -p "$bundle/Contents/MacOS"
    install -m 755 "$binary_directory/QuietFacet" "$bundle/Contents/MacOS/QuietFacet"
    cp Resources/DisplayPanelInfo.plist "$bundle/Contents/Info.plist"
    plutil -remove CFBundleIconFile "$bundle/Contents/Info.plist"
    plutil -remove CFBundleURLTypes "$bundle/Contents/Info.plist"
done
plutil -replace CFBundleIdentifier -string "$identifier" "$app/Contents/Info.plist"
plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
plutil -insert QuietFacetCaptureReportPath -string "$report" "$app/Contents/Info.plist"
plutil -insert QuietFacetCaptureFixturePath -string "$fixture" "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$fixture_identifier" "$fixture/Contents/Info.plist"
plutil -replace CFBundleName -string 'QuietFacet Capture Fixture' "$fixture/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --force --sign - "$fixture"
codesign --verify --strict "$app"
codesign --verify --strict "$fixture"
printf '%s\n' "$app"
