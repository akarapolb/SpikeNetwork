# Spike Connect desktop (Tauri 2)

First slice of the desktop app (ADR 0019). The screens follow `../docs/desktop-prototype/`. **Unreviewed prototype: do not use it for real secrets.**

## Layout
| Path | What |
|---|---|
| `src-tauri/src/api.rs` | All the app's logic as plain functions over a `Session` (tested without a window) |
| `src-tauri/src/lib.rs` | Thin Tauri commands over `api`; holds the unlocked session in memory |
| `src-tauri/tests/api.rs` | Tests against a real relay |
| `ui/` | The webview UI: `index.html`, `app.css`, `app.js`. No framework, no npm, no build step, no remote content (strict CSP) |

Keys and cryptography stay in the Rust process. The UI only gets names, message text and request summaries.

## Run it
It is its own Cargo workspace, so the main `cargo test --all` does not build it.
```sh
cd desktop/src-tauri
cargo run                      # first build compiles Tauri: about 10 minutes
cargo test                     # 26 tests (24 API against a real relay, 2 unit), a few seconds
```
You need a relay and the WebView2 runtime (built into Windows 11). A relay on this computer is fine for a trial:
```sh
cargo run -q -p spike-relay -- --listen 127.0.0.1:8787 --insecure-no-tls
```
State lives in the platform app-data directory (`network.spike.connect`). To run a second identity on one machine, set `SPIKE_DESKTOP_HOME` to another directory. A desktop home is a normal `Home`: the CLI can open it with `--home`.

## Two computers
See `../docs/deploy-relay.md` to run a relay another computer can reach. In the app: **Settings → Home relay** (your relay's `wss://` address) and, for a self-signed certificate, **Trust for a relay you run yourself → Choose certificate file**. **Test connection** says whether it works and why not. Plain `ws://` to another computer is refused unless you allow it in Settings, with a warning.

## Installer and updates
`cargo install tauri-cli --version "^2" --locked` once (about 10 minutes), then:
```sh
cd desktop/src-tauri
cargo tauri build --bundles nsis
```
The installer lands in `target/release/bundle/nsis/` (per-user, no administrator rights). On macOS, run `./desktop/build-macos.sh` to build a Universal binary (`arm64` + `x86_64`) packed into `dist/spike-connect-<version>-macos-universal.dmg` and `.app.tar.gz` (set `APPLE_SIGNING_IDENTITY` and `APPLE_NOTARY_PROFILE` for Developer ID signing & notarization). Release builds need the update signing key (`TAURI_SIGNING_PRIVATE_KEY`, see `../docs/desktop-release.md`); add `--config tauri.updater.conf.json` to the command above, or CI does it. Releases are made by pushing a `v<version>` tag: `.github/workflows/release.yml` builds, signs and publishes the Windows, macOS (Universal) and Linux packages and `latest.json`, which installed copies read to update themselves in the background. The installer is still unsigned by Windows (SmartScreen warns) until a code-signing certificate is added.

## Built
Create and unlock an identity; chats; send and receive; add contacts by pasted card; verify; relay setting; **instant delivery** (a background listener with keepalive; ADR 0020), **message requests** (strangers who introduce themselves wait for your decision; ADR 0021) and a block list, **edit and delete** your own messages, **removing a device**, **relay trust** (custom certificate, test button, opt-in plain `ws://`), **idle auto-lock** and **attention** (window title count, taskbar flash), **attachments** (attach button, files up to 100 MB encrypted before upload, Save writes to Downloads and never overwrites); **small groups** of up to 20 people (ADR 0024: create, write, members and settings, invites you can join, decline or block with the decision reaching your other devices, files for the whole group, the last 7 days for new members when the group offers it, remove, leave; senders you have not verified are marked and history shared with you says who shared it); **large groups** (up to 500 people on MLS, ADR 0025, experimental: create, invitations you accept, write, add and remove people as an admin, rename, make another admin, choose who may add, leave, your other devices join automatically, instant delivery; no files or history for new members yet; `node desktop/drive_large.mjs` drives three real windows through one), **agent grants** (create, change, revoke, typed-only, limits) and approvals; **devices and linking** (a Devices screen, "link this computer" at first start, and "Link a new device" on your main device, with the safety-code comparison and history choice).

## Not built yet
Calls, search, Windows Hello, a tray icon and desktop notification banners (the taskbar flashes and the title shows a count instead), signed builds in practice (the scaffolding needs your certificate and keys), a scanner for the QR code (the new device shows one; a phone app to scan it does not exist yet, so on a computer you still paste the code). The listener and the polling pause while this computer is waiting to be linked, because a sync would consume the link frames.

## Developer notes
- `src-tauri/capabilities/default.json` is what the window may ask Tauri to do: listening for the backend's events and nothing else. Without it the page cannot listen and the screen only refreshes on the 60-second poll (ADR 0020).
- Raw file bytes go over Tauri's binary IPC as the request body, with the contact, file name and caption as percent-encoded headers (`x-contact`, `x-filename`, `x-caption`). The UI's `invoke` wrapper must pass the third `options` argument through.
- `SPIKE_DESKTOP_DOWNLOADS` overrides where Save writes (default: the Downloads folder).
- Debug builds print what the listener does to stderr (`[listener] connecting`, `woken by the relay`); release builds are silent.
- To drive the real app from a script: start it with `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS=--remote-debugging-port=9222` and a separate `WEBVIEW2_USER_DATA_FOLDER`, then connect over the Chrome DevTools protocol (evaluate JavaScript, capture screenshots). Several instances need different `SPIKE_DESKTOP_HOME` and port values.
- Linking codes are now about 330 characters (`spikelink2:`, raw bytes in base64url; the old 850-character `spikelink1:` form is still accepted) and the new device also shows them as a QR code. They are meant to be pasted or scanned, not typed. Nothing scans the QR yet: the phone app does not exist.

## Known gaps
- The passphrase crosses the bridge once as a JavaScript string, which cannot be zeroized (ADR 0019).
- Calls and the installer have been exercised on Windows and macOS (`./desktop/build-macos.sh` produces a Universal `.dmg` with native macOS menus and microphone/camera/local-network usage descriptions). Linux packages (deb, AppImage) are built under WSL on WebKitGTK 4.1, but calls are not wired up there: WebKitGTK denies the microphone unless the app answers its permission request.

**Backup and recovery** (ADR 0029): Settings makes an encrypted backup file in Downloads (a generated key or your own passphrase; history optional), and the create screen has "Restore from a backup file", which brings the identity back as a new device and signs out the others. `node desktop/drive_backup.mjs` drives two real windows through losing the only computer and restoring.

**Your name and passphrase** (ADR 0038, ADR 0003): Settings > Identity has **Name** (offered to people you write to first, inside the encrypted introduction; a request's Accept suggests it, and each contact can rename you) and **Passphrase · Change** (re-seals this computer's keys; other devices keep their own). `node desktop/drive_identity.mjs` drives both through two real windows.
