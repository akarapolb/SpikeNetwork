#!/usr/bin/env bash
# Archive SpikeConnect (Release) and optionally upload directly to TestFlight / App Store Connect.
#
# Usage:
#   DEVELOPMENT_TEAM=XXXXXXXXXX ./ios/archive-testflight.sh                # Archive + export IPA only
#   DEVELOPMENT_TEAM=XXXXXXXXXX ./ios/archive-testflight.sh --upload       # Archive + upload to TestFlight
#
# Optional overrides:
#   BUNDLE_ID=com.example.spikeconnect   (also sets NotificationService to ${BUNDLE_ID}.notificationservice)
#   BUILD_NUMBER=2
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IOS_DIR="$ROOT/ios"
ARCHIVE_PATH="/tmp/SpikeConnect.xcarchive"
EXPORT_DIR="/tmp/SpikeConnect-Export"

TEAM="${DEVELOPMENT_TEAM:-}"
BUNDLE_ID="${BUNDLE_ID:-network.spike.connect}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
DO_UPLOAD=0

for arg in "$@"; do
  case "$arg" in
    --upload) DO_UPLOAD=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

if [[ -z "$TEAM" ]]; then
  echo "ERROR: Set DEVELOPMENT_TEAM=<YOUR_10_CHAR_APPLE_TEAM_ID>" >&2
  exit 1
fi

if [[ ! -d "$IOS_DIR/Frameworks/SpikeEngine.xcframework/ios-arm64" ]]; then
  echo "==> Building Release SpikeEngine.xcframework first..."
  "$IOS_DIR/build-native.sh" --release
fi

if [[ ! -d "$IOS_DIR/Frameworks/WebRTC.xcframework" ]]; then
  echo "==> Fetching WebRTC.xcframework..."
  "$IOS_DIR/fetch-webrtc.sh"
fi

rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"

echo "==> Archiving SpikeConnect (Team=$TEAM, Build=$BUILD_NUMBER)"
xcodebuild \
  -project "$IOS_DIR/SpikeConnect.xcodeproj" \
  -scheme SpikeConnect \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive

EXPORT_PLIST="/tmp/SpikeConnect-ExportOptions.plist"
DESTINATION=$([[ "$DO_UPLOAD" -eq 1 ]] && echo "upload" || echo "export")

cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>${DESTINATION}</string>
	<key>method</key>
	<string>app-store-connect</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${TEAM}</string>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<true/>
</dict>
</plist>
EOF

echo "==> Running exportArchive (destination=$DESTINATION)"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -allowProvisioningUpdates

echo "==> Done! Archive: $ARCHIVE_PATH | Export: $EXPORT_DIR"
