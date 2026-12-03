#!/bin/sh
set -eu

source="$1"
output="$2"
staging="$(mktemp -d)"
trap 'find "$staging" -depth -delete' EXIT
iconset="$staging/QuietFacet.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina="$((size * 2))"
    sips -z "$retina" "$retina" "$source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$output"
