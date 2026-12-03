#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

package="$1"
identity="${QUIETFACET_SIGN_IDENTITY:--}"
installer_identity="${QUIETFACET_INSTALLER_IDENTITY:-}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
library="$scratch/payload/Library"
driver="$library/Audio/Plug-Ins/HAL/QuietFacetAudio.driver"
channel="$library/Application Support/QuietFacet/AudioChannel"
mkdir -p "$driver/Contents/MacOS" "$scratch/scripts" "$(dirname "$channel")" "$library/LaunchDaemons"
cp Resources/AudioInstaller/DriverInfo.plist "$driver/Contents/Info.plist"
install -m 644 Resources/AudioInstaller/AudioChannel.plist "$library/LaunchDaemons/local.quietfacet.audio.channel.plist"
install -m 755 Resources/AudioInstaller/postinstall "$scratch/scripts/postinstall"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -O -emit-library -framework CoreAudio \
    Sources/AudioDriver/*.swift Sources/AudioTransport/ExternalAudioConfiguration.swift \
    Sources/AudioTransport/StereoFIFO.swift Sources/AudioTransport/SharedDisplayAudioBuffer.swift \
    Sources/AudioTransport/DisplayAudioChannel.swift Sources/AudioTransport/DisplayAudioError.swift \
    -o "$driver/Contents/MacOS/QuietFacetAudio"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -O Sources/AudioChannel/main.swift -o "$channel"
app_identifier="$(plutil -extract CFBundleIdentifier raw Resources/DisplayPanelInfo.plist)"
requirement="identifier \"$app_identifier\""
if [ "$identity" != - ]; then
    codesign --force --sign "$identity" --timestamp=none "$driver"
    team="$(codesign -d --verbose=4 "$driver" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    case "$team" in
        ''|*[!A-Z0-9]*) printf '%s\n' 'The audio component requires an Apple signing team.' >&2; exit 2 ;;
    esac
    requirement="anchor apple generic and $requirement and certificate leaf[subject.OU] = \"$team\""
fi
plutil -insert QuietFacetClientRequirement -string "$requirement" "$driver/Contents/Info.plist"
if [ "$identity" = - ]; then
    codesign --force --sign - "$driver"
    codesign --force --identifier local.quietfacet.audio.channel --sign - "$channel"
else
    codesign --force --sign "$identity" --timestamp "$driver"
    codesign --force --identifier local.quietfacet.audio.channel --sign "$identity" --options runtime --timestamp "$channel"
fi
codesign --verify --strict "$driver"
codesign --verify --strict "$channel"
if [ -n "$installer_identity" ]; then
    set -- --sign "$installer_identity"
else
    set --
fi
version="$(plutil -extract CFBundleVersion raw "$driver/Contents/Info.plist")"
pkgbuild --root "$scratch/payload" --scripts "$scratch/scripts" --identifier local.quietfacet.audio.installer \
    --version "$version" --install-location / "$@" "$package"
