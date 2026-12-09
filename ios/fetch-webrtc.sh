#!/usr/bin/env bash
# Fetch the pinned Google WebRTC iOS XCFramework (stasel/WebRTC M158) into ios/Frameworks/WebRTC.xcframework.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/ios/Frameworks"
URL="https://github.com/stasel/WebRTC/releases/download/158.0.0/WebRTC-M158.xcframework.zip"
TMP_ZIP="/tmp/WebRTC-M158.xcframework.zip"

mkdir -p "$DEST"
if [[ ! -f "$TMP_ZIP" ]]; then
  echo "==> Downloading WebRTC-M158.xcframework.zip"
  curl -fL -o "$TMP_ZIP" "$URL"
fi

rm -rf "$DEST/WebRTC.xcframework"
echo "==> Extracting to $DEST/WebRTC.xcframework"
unzip -q "$TMP_ZIP" -d "$DEST"
echo "==> Done: $DEST/WebRTC.xcframework"
