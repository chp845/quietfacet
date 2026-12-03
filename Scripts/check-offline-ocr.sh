#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
output=".build/OfflineOCR"
mkdir -p "$output"
xcrun swiftc -swift-version 6 -O Sources/DisplayPanel/Capture/TextRecognition.swift \
    Probes/OfflineOCR/main.swift -o "$output/QuietFacetOfflineOCR"
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "$output/QuietFacetOfflineOCR" > "$output/results.json"
cat "$output/results.json"
