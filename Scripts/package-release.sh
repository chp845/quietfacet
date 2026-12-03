#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root="$(pwd -P)"
mode="${1:-}"
case "$mode" in
    --local|--notarize) ;;
    *) printf '%s\n' "Usage: $0 --local | --notarize" >&2; exit 2 ;;
esac

if [ "$mode" = --notarize ]; then
    : "${QUIETFACET_SIGN_IDENTITY:?Set a Developer ID Application signing identity.}"
    : "${QUIETFACET_APP_GROUP:?Set the authorized Team ID App Group.}"
    : "${QUIETFACET_NOTARY_PROFILE:?Set the notarytool keychain profile.}"
    case "$QUIETFACET_SIGN_IDENTITY" in
        -) printf '%s\n' "Notarization requires Developer ID signing." >&2; exit 2 ;;
    esac
    xcrun --find notarytool >/dev/null
    xcrun --find stapler >/dev/null
fi

output="${QUIETFACET_RELEASE_OUTPUT:-$root/.build/Distribution}"
mkdir -p "$output"
staging="$(mktemp -d "$output/QuietFacet-build.XXXXXX")"
unset QUIETFACET_FINDER_ACCEPTANCE_PATH
if [ "$mode" = --local ]; then
    trap 'find "$staging" -depth -delete' EXIT
    app="$(QUIETFACET_BUILD_OUTPUT="$staging" QUIETFACET_SIGN_IDENTITY=- QUIETFACET_APP_GROUP= Scripts/build-app.sh)"
    channel=local
else
    app="$(QUIETFACET_BUILD_OUTPUT="$staging" Scripts/build-app.sh)"
    channel=notarized
fi

codesign --verify --deep --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
archive_name="QuietFacet-$version-$channel.zip"
if [ "$mode" = --notarize ]; then
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    submission="$staging/submission.zip"
    /usr/bin/ditto -c -k --keepParent "$app" "$submission"
    xcrun notarytool submit "$submission" --keychain-profile "$QUIETFACET_NOTARY_PROFILE" \
        --wait --output-format json > "$staging/notarization.json"
    [ "$(plutil -extract status raw "$staging/notarization.json")" = Accepted ]
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    if command -v syspolicy_check >/dev/null 2>&1; then
        syspolicy_check distribution "$app"
    else
        spctl --assess --type execute "$app"
    fi
fi

/usr/bin/ditto -c -k --keepParent "$app" "$staging/$archive_name"
unzip -tq "$staging/$archive_name" >&2
mv "$staging/$archive_name" "$output/$archive_name"
printf '%s\n' "$output/$archive_name"
