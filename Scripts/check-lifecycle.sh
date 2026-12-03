#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root="$(pwd -P)"
output="$root/.build/LifecycleAcceptance"
app="$output/QuietFacet Lifecycle Verification.app"
report="$output/results.json"
case "${1:-}" in
    "") ;;
    --visual) report="$output/visual-results.json" ;;
    --login-item) report="$output/login-item-results.json" ;;
    --menu-preview) report="$output/menu-preview-results.json" ;;
    *) printf '%s\n' "Usage: $0 [--visual | --login-item | --menu-preview]" >&2; exit 2 ;;
esac

swift build -c release --arch arm64 --product QuietFacet >&2
binary_directory="$(swift build -c release --arch arm64 --show-bin-path)"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/FileTemplates"
install -m 755 "$binary_directory/QuietFacet" "$app/Contents/MacOS/QuietFacet"
cp Resources/DisplayPanelInfo.plist "$app/Contents/Info.plist"
cp Sources/App/Displays/DisplaySupport.json "$app/Contents/Resources/DisplaySupport.json"
cp Resources/TerminalCompatibility.json "$app/Contents/Resources/TerminalCompatibility.json"
Scripts/build-app-icon.sh Resources/QuietFacetIcon.png "$app/Contents/Resources/QuietFacet.icns"
for template in Resources/FileTemplates/blank.*; do
    [ ! -f "$template" ] || cp "$template" "$app/Contents/Resources/FileTemplates/"
done
plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.quietfacet.QuietFacet.LifecycleVerification "$app/Contents/Info.plist"
plutil -replace CFBundleName -string 'QuietFacet Lifecycle Verification' "$app/Contents/Info.plist"
plutil -insert QuietFacetLifecycleReport -string "$report" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' '{}' > "$report"
open -g -n -W "$app" --args "$@"
cat "$report"
for check in startsHidden backgroundMenuFollowsPreference menuPanelOnDemand displayDetailsOnDemand opensSettings fallbackItems hiddenByPreference appearanceModes closesToBackground reopenDelegate \
             nativeSidebar settingsWindowHasNoMenuButton reopensFromStatusMenu experimentalMenuItem inlineShortcutRecording glassChrome \
             settingsInFooter launchAndColorSettings hideFromMenu restoreMenuIcon displayMenuVisible displaySlidersFirst displayMenuExpands externalOnlyHiDPI displayEntryScreens; do
    [ "$(plutil -extract "checks.$check" raw "$report")" = true ]
done
if [ "${1:-}" = --visual ]; then
    for preview in display-menu display-menu-expanded capture-light finder-light displays-light general-light terminal-settings finder-preferences capture-editor finder-dark finder-english; do
        test -s "$output/previews/$preview.png"
    done
fi
if [ "${1:-}" = --login-item ]; then
    [ "$(plutil -extract checks.loginItemRoundTrip raw "$report")" = true ]
fi
if [ "${1:-}" = --menu-preview ]; then
    [ "$(plutil -extract checks.menuResolutionPreview raw "$report")" = true ]
fi
