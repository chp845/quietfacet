#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir="$PWD/Probes/ExternalDisplayAudio"
output="$PWD/.build/ExternalDisplayAudio"
driver="$output/QuietFacetAudioProbe.driver"
relay="$output/QuietFacet Audio Probe.app"
relay_executable="$relay/Contents/MacOS/QuietFacetAudioProbeRelay"
installed="/Library/Audio/Plug-Ins/HAL/QuietFacetAudioProbe.driver"

build() {
    mkdir -p "$driver/Contents/MacOS" "$relay/Contents/MacOS"
    cp "$source_dir/DriverInfo.plist" "$driver/Contents/Info.plist"
    cp "$source_dir/RelayInfo.plist" "$relay/Contents/Info.plist"
    xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -O -emit-library -framework CoreAudio \
        -D AUDIO_PROBE Sources/AudioDriver/Driver.swift Sources/AudioTransport/ExternalAudioConfiguration.swift Sources/AudioTransport/StereoFIFO.swift -o "$driver/Contents/MacOS/QuietFacetAudioProbe"
    xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -O -parse-as-library \
        -framework AppKit -framework AVFoundation -framework CoreAudio \
        "$source_dir/Relay.swift" "$source_dir/ProbeLoopbackRelay.swift" Sources/AudioTransport/*.swift -o "$relay_executable"
    plutil -lint "$driver/Contents/Info.plist" "$relay/Contents/Info.plist"
    codesign --force --sign - "$driver"
    codesign --force --sign - "$relay"
    codesign --verify --strict "$driver"
    codesign --verify --strict "$relay"
}

case "${1:-build}" in
    build)
        build
        ;;
    install)
        build
        # The authorization dialog belongs to macOS. Audio pauses while Core Audio reloads.
        /usr/bin/osascript - "$driver" "$installed" <<'APPLESCRIPT'
on run argv
    set sourcePath to quoted form of item 1 of argv
    set installedPath to quoted form of item 2 of argv
    do shell script "/usr/bin/ditto " & sourcePath & " " & installedPath & " && /usr/sbin/chown -R root:wheel " & installedPath & " && /usr/bin/killall -TERM coreaudiod" with administrator privileges
end run
APPLESCRIPT
        ;;
    run)
        shift
        /usr/bin/open "$relay" --args "$@"
        ;;
    status)
        "$relay_executable" --status
        ;;
    uninstall)
        if [ -x "$relay_executable" ]; then
            "$relay_executable" --quit
        fi
        /usr/bin/osascript - "$installed" <<'APPLESCRIPT'
on run argv
    set installedPath to quoted form of item 1 of argv
    do shell script "if /bin/test -d " & installedPath & "; then /bin/rm -R " & installedPath & " && /usr/bin/killall -TERM coreaudiod; fi" with administrator privileges
end run
APPLESCRIPT
        ;;
    *)
        printf '%s\n' 'Usage: Scripts/probe-external-display-audio.sh [build|install|run [--meter]|status|uninstall]' >&2
        exit 2
        ;;
esac
