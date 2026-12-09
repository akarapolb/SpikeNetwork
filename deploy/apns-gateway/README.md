# Spike Connect APNs & PushKit VoIP Gateway

Minimal, zero-dependency Node.js HTTP/2 gateway implementing the iOS push architecture from [docs/ios-plan.md](../../docs/ios-plan.md).

- **Privacy:** `spike-relay` never sees Apple device tokens (it only receives opaque wake-up URLs); this gateway never sees message contents or sender identities (it receives the same content-free wake-up ping UnifiedPush receives).
- **Messages:** Sends an `alert` push with `mutable-content: 1` so `SpikeNotificationService` can wake, sync via `SpikeEngine`, and update the notification.
- **Calls:** Supports PushKit VoIP topic (`<bundle_id>.voip`) so iOS wakes CallKit immediately on incoming calls.

## Configuration (requires Apple Developer Program `.p8` APNs Key)

```bash
export APNS_KEY_PATH=/path/to/AuthKey_XXXXXXXXXX.p8
export APNS_KEY_ID=XXXXXXXXXX
export APNS_TEAM_ID=YYYYYYYYYY
export APNS_BUNDLE_ID=network.spike.connect
export APNS_SANDBOX=1               # 1 for Xcode debug builds, 0 for TestFlight / App Store
export PUBLIC_ORIGIN=https://push.example.com
node server.mjs
```

Or with Docker:

```bash
docker build -t spike-apns-gateway deploy/apns-gateway
docker run -p 8790:8790 \
  -v /path/to/AuthKey.p8:/keys/apns.p8:ro \
  -e APNS_KEY_PATH=/keys/apns.p8 \
  -e APNS_KEY_ID=XXXXXXXXXX \
  -e APNS_TEAM_ID=YYYYYYYYYY \
  -e PUBLIC_ORIGIN=https://push.example.com \
  spike-apns-gateway
```
