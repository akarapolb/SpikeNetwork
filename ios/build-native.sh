#!/usr/bin/env bash
# Build the Rust `spike-ios` static library and package it as `ios/Frameworks/SpikeEngine.xcframework`.
#
# Usage:
#   ./ios/build-native.sh            # Debug build for host simulator + iOS device
#   ./ios/build-native.sh --release  # Release build for host simulator + iOS device
#   ./ios/build-native.sh --sim-only # Fast debug build for host simulator only (x86_64 or arm64)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IOS_DIR="$ROOT/ios"
HEADERS="$IOS_DIR/rust/include"
OUT="$IOS_DIR/Frameworks/SpikeEngine.xcframework"

PROFILE="debug"
CARGO_FLAGS=()
SIM_ONLY=0
ALL_SIM=0

for arg in "$@"; do
  case "$arg" in
    --release)
      PROFILE="release"
      CARGO_FLAGS+=(--release)
      ;;
    --sim-only)
      SIM_ONLY=1
      ;;
    --all-sim)
      ALL_SIM=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

export PATH="$HOME/.cargo/bin:$PATH"
export IPHONEOS_DEPLOYMENT_TARGET="17.0"

HOST_ARCH="$(uname -m)"
if [[ "$HOST_ARCH" == "arm64" ]]; then
  HOST_SIM_TARGET="aarch64-apple-ios-sim"
else
  HOST_SIM_TARGET="x86_64-apple-ios"
fi

echo "==> Building spike-ios ($PROFILE) for simulator target: $HOST_SIM_TARGET"
cargo build --manifest-path "$ROOT/Cargo.toml" -p spike-ios --target "$HOST_SIM_TARGET" ${CARGO_FLAGS[@]+"${CARGO_FLAGS[@]}"}

SIM_LIB="$ROOT/target/$HOST_SIM_TARGET/$PROFILE/libspike_ios.a"

if [[ "$ALL_SIM" -eq 1 ]]; then
  OTHER_SIM_TARGET="$([[ "$HOST_SIM_TARGET" == "x86_64-apple-ios" ]] && echo "aarch64-apple-ios-sim" || echo "x86_64-apple-ios")"
  echo "==> Building spike-ios ($PROFILE) for other simulator target: $OTHER_SIM_TARGET"
  cargo build --manifest-path "$ROOT/Cargo.toml" -p spike-ios --target "$OTHER_SIM_TARGET" ${CARGO_FLAGS[@]+"${CARGO_FLAGS[@]}"}
  FAT_SIM_DIR="$ROOT/target/ios-sim-universal/$PROFILE"
  mkdir -p "$FAT_SIM_DIR"
  lipo -create \
    "$ROOT/target/$HOST_SIM_TARGET/$PROFILE/libspike_ios.a" \
    "$ROOT/target/$OTHER_SIM_TARGET/$PROFILE/libspike_ios.a" \
    -output "$FAT_SIM_DIR/libspike_ios.a"
  SIM_LIB="$FAT_SIM_DIR/libspike_ios.a"
fi

XC_ARGS=(-library "$SIM_LIB" -headers "$HEADERS")

if [[ "$SIM_ONLY" -eq 0 ]]; then
  echo "==> Building spike-ios ($PROFILE) for iOS device target: aarch64-apple-ios"
  cargo build --manifest-path "$ROOT/Cargo.toml" -p spike-ios --target aarch64-apple-ios ${CARGO_FLAGS[@]+"${CARGO_FLAGS[@]}"}
  DEV_LIB="$ROOT/target/aarch64-apple-ios/$PROFILE/libspike_ios.a"
  XC_ARGS+=(-library "$DEV_LIB" -headers "$HEADERS")
fi

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"

echo "==> Creating $OUT"
xcodebuild -create-xcframework "${XC_ARGS[@]}" -output "$OUT"
echo "==> Done: $OUT"
