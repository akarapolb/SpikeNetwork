import Foundation
import Security
import SpikeEngine
import UserNotifications

/// Notification Service Extension (`docs/ios-plan.md` §4).
///
/// When the APNs Push Gateway delivers a content-free alert (`mutable-content: 1`, "New message"),
/// iOS wakes this extension. If an App Group container (`group.network.spike.connect`) and a shared
/// Keychain unlock credential are available and previews are enabled, it opens the Rust engine,
/// runs `sync`, and rewrites the alert with the unread count/preview. Otherwise it safely delivers
/// the generic content-free notification without exposing anything.
final class NotificationService: UNNotificationServiceExtension {
    private static let appGroupID = "group.network.spike.connect"

    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttemptContent: UNMutableNotificationContent?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        guard let mutable = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        self.bestAttemptContent = mutable

        mutable.title = "Spike Connect"
        mutable.body = "New encrypted message"

        // If shared App Group storage is configured, attempt a quick encrypted sync.
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) {
            let spikeDir = groupURL.appendingPathComponent("spike", isDirectory: true)
            if FileManager.default.fileExists(atPath: spikeDir.path),
               let summary = syncForNotification(dataDir: spikeDir) {
                mutable.title = summary.title
                mutable.body = summary.body
                if let badge = summary.badge {
                    mutable.badge = NSNumber(value: badge)
                }
            }
        }

        contentHandler(mutable)
    }

    override func serviceExtensionTimeWillExpire() {
        if let contentHandler, let bestAttemptContent {
            contentHandler(bestAttemptContent)
        }
    }

    private func syncForNotification(dataDir: URL) -> (title: String, body: String, badge: Int?)? {
        guard let pass = readSharedPassphrase() else { return nil }
        guard let engine = dataDir.path.withCString({ spike_open($0) }) else { return nil }
        defer { spike_close(engine) }

        func callEnvelope(_ cmd: String, _ args: [String: Any] = [:]) -> [String: Any]? {
            let argsStr: String
            if let data = try? JSONSerialization.data(withJSONObject: args),
               let s = String(data: data, encoding: .utf8) {
                argsStr = s
            } else {
                argsStr = "{}"
            }
            guard let ptr = cmd.withCString({ cCmd in
                argsStr.withCString { cArgs in spike_call(engine, cCmd, cArgs) }
            }) else { return nil }
            defer { spike_free_string(ptr) }
            let raw = String(cString: ptr)
            guard let data = raw.data(using: .utf8),
                  let env = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  env["err"] == nil else { return nil }
            return env
        }

        func callJSON(_ cmd: String, _ args: [String: Any] = [:]) -> [String: Any]? {
            callEnvelope(cmd, args)?["ok"] as? [String: Any]
        }

        guard callEnvelope("unlock", ["passphrase": pass]) != nil else { return nil }
        defer { _ = callEnvelope("lock") }

        guard let sync = callJSON("sync") else { return nil }
        let received = (sync["received"] as? Int) ?? 0
        let groups = (sync["groups"] as? Int) ?? 0
        let reqs = (sync["message_requests"] as? Int) ?? 0
        let total = received + groups + reqs
        guard total > 0 else { return nil }

        let showPreview = UserDefaults(suiteName: Self.appGroupID)?.bool(forKey: "spike_notification_previews") ?? false
        if showPreview, let ov = callJSON("overview"),
           let contacts = ov["contacts"] as? [[String: Any]],
           let latest = contacts.first(where: { (($0["unread"] as? Int) ?? 0) > 0 }),
           let name = latest["name"] as? String {
            let preview = (latest["last"] as? String) ?? "New message"
            return (name, preview, total)
        }

        let body = total == 1 ? "1 new encrypted message" : "\(total) new encrypted messages"
        return ("Spike Connect", body, total)
    }

    private func readSharedPassphrase() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "network.spike.connect.passphrase",
            kSecAttrAccount as String: "vault",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
