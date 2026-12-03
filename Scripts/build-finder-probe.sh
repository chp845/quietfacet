#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root="$(pwd -P)"
probe_directory="$root/.build/FinderGroupProbe"
watched_directory="$probe_directory/Watched"
app="$probe_directory/QuietFacetFinderProbe.app"
extension="$app/Contents/PlugIns/QuietFacetFinderSyncProbe.appex"
resources="$root/Probes/FinderSync/Resources"
entitlements="$probe_directory/Probe.entitlements"
identity="${QUIETFACET_FINDER_SIGN_IDENTITY:--}"
group_id="${QUIETFACET_FINDER_GROUP_ID:-group.local.quietfacet.FinderProbe}"
case "${1:-}" in
    "") ;;
    --menu-only) group_id= ;;
    *) printf '%s\n' "Usage: $0 [--menu-only]" >&2; exit 2 ;;
esac
case "$group_id" in
    *[!a-zA-Z0-9.-]*) printf '%s\n' "Invalid App Group identifier." >&2; exit 2 ;;
esac

swift build -c release --arch arm64 --product QuietFacet >&2
swift build -c release --arch arm64 --product QuietFacetFinderSyncProbe >&2
binary_directory="$(swift build -c release --arch arm64 --show-bin-path)"

mkdir -p "$watched_directory" "$app/Contents/MacOS" "$extension/Contents/MacOS"
printf '%s\n' "QuietFacet Finder Sync probe target" > "$watched_directory/QuietFacet Finder Probe.txt"
cp "$binary_directory/QuietFacet" "$app/Contents/MacOS/"
cp "$binary_directory/QuietFacetFinderSyncProbe" "$extension/Contents/MacOS/"
cp "$resources/HostInfo.plist" "$app/Contents/Info.plist"
cp "$resources/ExtensionInfo.plist" "$extension/Contents/Info.plist"
cp "$resources/Probe.entitlements" "$entitlements"
if [ -z "$group_id" ]; then
    /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.application-groups' "$entitlements"
else
    /usr/libexec/PlistBuddy -c "Set :com.apple.security.application-groups:0 $group_id" "$entitlements"
fi

run_id="$(uuidgen)"
for plist in "$app/Contents/Info.plist" "$extension/Contents/Info.plist"; do
    plutil -insert FinderProbeDirectory -string "$watched_directory" "$plist"
    plutil -insert FinderProbeRunID -string "$run_id" "$plist"
    if [ -n "$group_id" ]; then
        plutil -insert FinderProbeGroupIdentifier -string "$group_id" "$plist"
    fi
done

codesign --force --sign "$identity" --entitlements "$entitlements" "$extension"
codesign --force --sign "$identity" --entitlements "$entitlements" "$app"
codesign --verify --strict --verbose=2 "$extension"
codesign --verify --deep --strict --verbose=2 "$app"

if [ -n "$group_id" ] && [ "$identity" != - ]; then
    host_team="$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    extension_team="$(codesign -dv --verbose=4 "$extension" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    if [ -z "$host_team" ] || [ "$host_team" = "not set" ] || [ "$host_team" != "$extension_team" ]; then
        printf '%s\n' "The host and extension must carry the same Apple Developer Team ID." >&2
        exit 1
    fi
    case "$group_id" in
        "$host_team".*) ;;
        *) printf '%s\n' "QUIETFACET_FINDER_GROUP_ID must begin with $host_team." >&2; exit 1 ;;
    esac
fi

printf '%s\n' "$app"
