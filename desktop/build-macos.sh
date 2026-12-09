#!/usr/bin/env bash
# Build Spike Connect for macOS as a Universal (.app + .dmg + .app.tar.gz) bundle
# supporting both Apple Silicon (arm64) and Intel (x86_64) Macs.
#
# Usage:
#   ./desktop/build-macos.sh                           # Universal build (ad-hoc signed)
#   APPLE_SIGNING_IDENTITY="Apple Development: ..." ./desktop/build-macos.sh
#   APPLE_SIGNING_IDENTITY="Developer ID Application: ..." APPLE_NOTARY_PROFILE="spike-notary" ./desktop/build-macos.sh
#   SINGLE_ARCH=x86_64 ./desktop/build-macos.sh        # Faster single-arch dev build
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAURI_DIR="$ROOT/desktop/src-tauri"
DIST_DIR="$ROOT/dist"
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"
export GIT_CONFIG_GLOBAL="${GIT_CONFIG_GLOBAL:-/dev/null}"

VERSION="$(node -p "require('$TAURI_DIR/tauri.conf.json').version")"
APP_NAME="Spike Connect"
BUNDLE_ID="$(node -p "require('$TAURI_DIR/tauri.conf.json').identifier")"
MIN_MACOS="$(node -p "require('$TAURI_DIR/tauri.conf.json').bundle.macOS.minimumSystemVersion || '12.0'")"
SIGN_ID="${APPLE_SIGNING_IDENTITY:--}"
NOTARY_PROFILE="${APPLE_NOTARY_PROFILE:-}"
SINGLE_ARCH="${SINGLE_ARCH:-}"
OFFLINE_FLAG="${CARGO_OFFLINE:+--offline}"

mkdir -p "$DIST_DIR"

echo "==> Building Spike Connect v${VERSION} for macOS (Tauri 2 + Rust)"

if [[ -n "$SINGLE_ARCH" ]]; then
  TARGET="${SINGLE_ARCH}-apple-darwin"
  echo "==> Compiling single target: $TARGET"
  "$CARGO" build --release $OFFLINE_FLAG --manifest-path "$TAURI_DIR/Cargo.toml" --target "$TARGET"
  UNIVERSAL_BIN="$TAURI_DIR/target/$TARGET/release/spike-desktop"
  ARCH_SUFFIX="$SINGLE_ARCH"
else
  echo "==> Compiling arm64 (aarch64-apple-darwin) + x86_64 (x86_64-apple-darwin)"
  "$CARGO" build --release $OFFLINE_FLAG --manifest-path "$TAURI_DIR/Cargo.toml" --target aarch64-apple-darwin
  "$CARGO" build --release $OFFLINE_FLAG --manifest-path "$TAURI_DIR/Cargo.toml" --target x86_64-apple-darwin

  mkdir -p "$TAURI_DIR/target/universal-apple-darwin/release"
  UNIVERSAL_BIN="$TAURI_DIR/target/universal-apple-darwin/release/spike-desktop"
  lipo -create \
    "$TAURI_DIR/target/aarch64-apple-darwin/release/spike-desktop" \
    "$TAURI_DIR/target/x86_64-apple-darwin/release/spike-desktop" \
    -output "$UNIVERSAL_BIN"
  ARCH_SUFFIX="universal"
fi

echo "==> Binary architectures:"
lipo -info "$UNIVERSAL_BIN"

STAGE_DIR="$(mktemp -d /tmp/spike-macos-stage.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT

APP_BUNDLE="$STAGE_DIR/${APP_NAME}.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$UNIVERSAL_BIN" "$APP_BUNDLE/Contents/MacOS/spike-desktop"
chmod +x "$APP_BUNDLE/Contents/MacOS/spike-desktop"
cp "$TAURI_DIR/icons/icon.icns" "$APP_BUNDLE/Contents/Resources/icon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>English</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>spike-desktop</string>
  <key>CFBundleIconFile</key>
  <string>icon.icns</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>CSResourcesFileMapped</key>
  <true/>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.social-networking</string>
  <key>LSMinimumSystemVersion</key>
  <string>${MIN_MACOS}</string>
  <key>LSRequiresCarbon</key>
  <true/>
  <key>NSCameraUsageDescription</key>
  <string>Spike Connect uses the camera during end-to-end encrypted video calls.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Spike Connect uses the microphone during end-to-end encrypted voice and video calls.</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Spike Connect can connect directly to your other devices and contacts on the local network when Direct Connections are enabled.</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Signing ${APP_NAME}.app (identity: ${SIGN_ID})"
if [[ "$SIGN_ID" == "-" ]]; then
  codesign --force --deep --sign - \
    --entitlements "$TAURI_DIR/entitlements.plist" \
    "$APP_BUNDLE"
else
  codesign --force --deep --options runtime --timestamp \
    --sign "$SIGN_ID" \
    --entitlements "$TAURI_DIR/entitlements.plist" \
    "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

OUT_APP="$DIST_DIR/${APP_NAME}.app"
rm -rf "$OUT_APP"
cp -R "$APP_BUNDLE" "$OUT_APP"

OUT_TAR="$DIST_DIR/spike-connect-${VERSION}-macos-${ARCH_SUFFIX}.app.tar.gz"
tar -C "$STAGE_DIR" -czf "$OUT_TAR" "${APP_NAME}.app"

DMG_ROOT="$STAGE_DIR/dmg-root"
mkdir -p "$DMG_ROOT"
cp -R "$APP_BUNDLE" "$DMG_ROOT/"
ln -s /Applications "$DMG_ROOT/Applications"

OUT_DMG="$DIST_DIR/spike-connect-${VERSION}-macos-${ARCH_SUFFIX}.dmg"
rm -f "$OUT_DMG"
echo "==> Creating DMG: $OUT_DMG"
hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "$DMG_ROOT" \
  -ov -format UDZO \
  "$OUT_DMG"

if [[ "$SIGN_ID" != "-" ]]; then
  codesign --force --timestamp --sign "$SIGN_ID" "$OUT_DMG" || true
fi

if [[ -n "$NOTARY_PROFILE" && "$SIGN_ID" != "-" ]]; then
  echo "==> Submitting DMG for Apple Notarization (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$OUT_DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT_DMG"
  xcrun stapler staple "$OUT_APP"
fi

echo "==> macOS build complete:"
ls -lh "$OUT_DMG" "$OUT_TAR"
