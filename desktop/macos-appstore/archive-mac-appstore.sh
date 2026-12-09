#!/usr/bin/env bash
# Archive Spike Connect for macOS (App Sandbox, no self-updater) and upload to App Store Connect / TestFlight.
#
# Usage:
#   DEVELOPMENT_TEAM=7C6MVG63ZN ./desktop/macos-appstore/archive-mac-appstore.sh --upload
#   DEVELOPMENT_TEAM=7C6MVG63ZN BUILD_NUMBER=2 ./desktop/macos-appstore/archive-mac-appstore.sh --upload
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TAURI_DIR="$ROOT/desktop/src-tauri"
MAS_DIR="$ROOT/desktop/macos-appstore"
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
export GIT_CONFIG_GLOBAL="${GIT_CONFIG_GLOBAL:-/dev/null}"

TEAM="${DEVELOPMENT_TEAM:-7C6MVG63ZN}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
DO_UPLOAD=0
SKIP_RUST_BUILD="${SKIP_RUST_BUILD:-0}"
OFFLINE_FLAG="${CARGO_OFFLINE:+--offline}"

for arg in "$@"; do
  case "$arg" in
    --upload) DO_UPLOAD=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

MAS_BIN="$TAURI_DIR/target/universal-apple-darwin/release/spike-desktop-mas"

if [[ "$SKIP_RUST_BUILD" != "1" || ! -f "$MAS_BIN" ]]; then
  echo "==> Building Universal Mac App Store Rust binary (--no-default-features, no self-updater)"
  "$CARGO" build --release $OFFLINE_FLAG --no-default-features --manifest-path "$TAURI_DIR/Cargo.toml" --target aarch64-apple-darwin
  "$CARGO" build --release $OFFLINE_FLAG --no-default-features --manifest-path "$TAURI_DIR/Cargo.toml" --target x86_64-apple-darwin
  mkdir -p "$(dirname "$MAS_BIN")"
  lipo -create \
    "$TAURI_DIR/target/aarch64-apple-darwin/release/spike-desktop" \
    "$TAURI_DIR/target/x86_64-apple-darwin/release/spike-desktop" \
    -output "$MAS_BIN"
fi

echo "==> Universal MAS binary:"
lipo -info "$MAS_BIN"

ARCHIVE_PATH="/tmp/SpikeConnectMac.xcarchive"
EXPORT_DIR="/tmp/SpikeConnectMac-Export"
EXPORT_PLIST="/tmp/SpikeConnectMac-ExportOptions.plist"
rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"

echo "==> Archiving SpikeConnectMac (Team=$TEAM, Build=$BUILD_NUMBER)"
xcodebuild \
  -project "$MAS_DIR/SpikeConnectMac.xcodeproj" \
  -scheme SpikeConnectMac \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive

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
  <key>raiseProfileSupportOptionalToRequired</key>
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
