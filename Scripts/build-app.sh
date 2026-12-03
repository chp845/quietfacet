#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root="$(pwd -P)"
output="${QUIETFACET_BUILD_OUTPUT:-$root/.build/Products}"
app="$output/QuietFacet.app"
extension="$app/Contents/PlugIns/QuietFacetFinderSync.appex"
identity="${QUIETFACET_SIGN_IDENTITY:--}"
group="${QUIETFACET_APP_GROUP:-}"

case "$group" in *[!A-Za-z0-9.-]*) printf '%s\n' "Invalid App Group identifier." >&2; exit 2 ;; esac
if [ -n "$group" ] && [ "$identity" = - ]; then
    printf '%s\n' "A configured App Group requires an Apple signing identity." >&2
    exit 2
fi

swift build -c release --arch arm64 --product QuietFacet >&2
swift build -c release --arch arm64 --product QuietFacetFinderSync >&2
binary_directory="$(swift build -c release --arch arm64 --show-bin-path)"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/FileTemplates" "$extension/Contents/MacOS"

install -m 755 "$binary_directory/QuietFacet" "$app/Contents/MacOS/QuietFacet"
install -m 755 "$binary_directory/QuietFacetFinderSync" "$extension/Contents/MacOS/QuietFacetFinderSync"
cp Resources/DisplayPanelInfo.plist "$app/Contents/Info.plist"
cp Resources/FinderExtensionInfo.plist "$extension/Contents/Info.plist"
if [ -n "${QUIETFACET_FINDER_ACCEPTANCE_PATH:-}" ]; then
    plutil -insert QuietFacetFinderAcceptancePath -string "$QUIETFACET_FINDER_ACCEPTANCE_PATH" "$extension/Contents/Info.plist"
fi
cp Sources/App/Displays/DisplaySupport.json "$app/Contents/Resources/DisplaySupport.json"
if [ "$identity" = - ]; then
    plutil -insert LocalDisplaySupport -json "$(cat Resources/LocalDisplaySupport.json)" "$app/Contents/Info.plist"
fi
cp Resources/TerminalCompatibility.json "$app/Contents/Resources/TerminalCompatibility.json"
rm -f "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
Scripts/build-audio-component.sh "$app/Contents/Resources/QuietFacetAudio.pkg" >&2
Scripts/build-app-icon.sh Resources/QuietFacetIcon.png "$app/Contents/Resources/QuietFacet.icns"
for template in Resources/FileTemplates/blank.*; do
    [ ! -f "$template" ] || cp "$template" "$app/Contents/Resources/FileTemplates/"
done

host_entitlements="$output/Host.entitlements"
extension_entitlements="$output/FinderExtension.entitlements"
plutil -create xml1 "$host_entitlements"
cp Resources/FinderExtension.entitlements "$extension_entitlements"
if [ -n "$group" ]; then
    for plist in "$app/Contents/Info.plist" "$extension/Contents/Info.plist"; do
        plutil -insert QuietFacetAppGroup -string "$group" "$plist"
    done
    for entitlement in "$host_entitlements" "$extension_entitlements"; do
        /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' "$entitlement"
        /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups:0 string $group" "$entitlement"
    done
elif [ "$identity" = - ]; then
    for plist in "$app/Contents/Info.plist" "$extension/Contents/Info.plist"; do
        plutil -insert QuietFacetLocalFinderChannel -bool true "$plist"
    done
    local_entitlement=com.apple.security.temporary-exception.files.home-relative-path.read-write
    /usr/libexec/PlistBuddy -c "Add :$local_entitlement array" "$extension_entitlements"
    /usr/libexec/PlistBuddy -c "Add :$local_entitlement:0 string '/Library/Application Support/QuietFacet/FinderLocal/'" "$extension_entitlements"
fi

if [ "$identity" = - ]; then
    codesign --force --sign - --entitlements "$extension_entitlements" "$extension"
    codesign --force --sign - --entitlements "$host_entitlements" "$app"
else
    codesign --force --sign "$identity" --options runtime --timestamp --entitlements "$extension_entitlements" "$extension"
    codesign --force --sign "$identity" --options runtime --timestamp --entitlements "$host_entitlements" "$app"
    if [ -n "$group" ]; then
        host_team="$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
        extension_team="$(codesign -dv --verbose=4 "$extension" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
        case "$group" in
            "$host_team".*) [ -n "$host_team" ] && [ "$host_team" = "$extension_team" ] ;;
            *) printf '%s\n' "The App Group must use the shared signing Team ID prefix." >&2; exit 1 ;;
        esac
    fi
fi
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
