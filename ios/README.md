# Spike Connect for iOS (SwiftUI + Rust Engine)

Native SwiftUI iOS / iPadOS app backed by the same Rust [`spike-app`](../app/src/bridge.rs) engine used by the Android and desktop apps (following [docs/ios-plan.md](../docs/ios-plan.md)).

## Architecture

| Layer | Path | Purpose |
|---|---|---|
| Rust C ABI crate | [`ios/rust/`](rust/) (`spike-ios`) | 4-function C ABI (`spike_open`, `spike_call`, `spike_free_string`, `spike_close`) over `spike_app::bridge::Engine` |
| Native XCFramework | `ios/Frameworks/SpikeEngine.xcframework` | Built by [`ios/build-native.sh`](build-native.sh) for Simulator + iOS device (`aarch64-apple-ios`) |
| Swift Bridge & State | [`ios/SpikeConnect/Engine/`](SpikeConnect/Engine/) | `Bridge.swift` (async FFI off main actor), `Models.swift`, `AppModel.swift` (relay listener + auto-lock), `KeychainLock.swift` (Face ID / Touch ID) |
| SwiftUI Views & Theme | [`ios/SpikeConnect/Views/`](SpikeConnect/Views/), [`Theme/`](SpikeConnect/Theme/) | "Quiet ink, one signal" palette + Geist fonts, Gate / Face ID unlock, Chats, 1:1 & Group Conversation, Contacts / QR / Invites, Message Requests, Agents approval & audit log, Devices, Settings |
| Xcode Project | [`ios/SpikeConnect.xcodeproj`](SpikeConnect.xcodeproj) | iOS 17+ app target (`SpikeConnect`) + XCTest target (`SpikeConnectTests`) |

## Prerequisites (Mac)

- Xcode 16+ (with iOS Simulator runtime installed)
- Rust stable toolchain (`rustup`) with iOS targets:
  ```sh
  rustup target add aarch64-apple-ios x86_64-apple-ios aarch64-apple-ios-sim
  ```

## Build Native Dependencies (`SpikeEngine.xcframework` & `WebRTC.xcframework`)

```sh
# 1. Build Rust SpikeEngine.xcframework (Simulator + physical iPhone arm64):
./ios/build-native.sh

# 2. Fetch pinned Google WebRTC M158 XCFramework for Voice/Video Calls:
./ios/fetch-webrtc.sh

# 3. Regenerate Xcode project if needed:
python3 ios/gen_xcodeproj.py
```

## Push Notifications & VoIP Gateway

- The Xcode project includes the `SpikeNotificationService` extension target (embedded in `SpikeConnect.app/PlugIns/`).
- A zero-dependency Node.js HTTP/2 APNs + PushKit VoIP Gateway is included in [`deploy/apns-gateway/`](../deploy/apns-gateway/). Configure it with your Apple Developer `.p8` key, enable **Push Notifications** and **App Groups** (`group.network.spike.connect`) in Xcode Signing & Capabilities, and enter your gateway URL in **Settings → Push notifications**.

## Run in Xcode

1. Open `ios/SpikeConnect.xcodeproj` in Xcode.
2. Select the **SpikeConnect** scheme and any iOS Simulator (e.g. iPhone 17 Pro / iPhone 15 Pro), then press **Run (⌘R)**.
3. To install on a **physical iPhone**:
   - Select the **SpikeConnect** target → **Signing & Capabilities**.
   - Choose your **Apple Developer Team** (and change `Bundle Identifier` if `network.spike.connect` is taken).
   - Connect your iPhone and press **Run (⌘R)**.

## Local End-to-End Test with `spike-relay`

The iOS Simulator shares `127.0.0.1` with your Mac:

```sh
# Terminal 1: start a local relay
cargo run -p spike-relay -- --listen 127.0.0.1:8787 --insecure-no-tls

# In the iOS app:
# 1. Create an identity (passphrase >= 10 chars)
# 2. Go to Settings → enable "Allow plain ws://" → set Relay URL to ws://127.0.0.1:8787 → Save & Test connection
# 3. Tap "+" on Chats → My Code → Copy my card (or Create invite link)
# 4. Exchange cards with `spike` CLI or desktop app and chat E2EE in real time!
```

## Run Tests

```sh
# Rust C ABI unit test
cargo test -p spike-ios

# iOS XCTest (creates identity, reads overview, generates QR matrix, locks & unlocks via SpikeEngine)
xcodebuild -project ios/SpikeConnect.xcodeproj -scheme SpikeConnect \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

## Regenerating the Xcode Project

If you add or remove Swift files, update `ios/gen_xcodeproj.py` and re-run:

```sh
python3 ios/gen_xcodeproj.py
```
