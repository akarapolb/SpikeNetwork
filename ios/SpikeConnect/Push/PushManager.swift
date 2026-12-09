import Foundation
import PushKit
import UIKit
import UserNotifications

/// Handles APNs alert push tokens and PushKit VoIP tokens (`docs/ios-plan.md` §4).
///
/// The relay never sees an Apple token: this manager posts `{ apns_token, voip_token }` to the
/// configured APNs Push Gateway (`deploy/apns-gateway/`), receives an opaque wake-up URL, and
/// passes that URL to the Rust engine via `push_register`.
@MainActor
final class PushManager: NSObject, ObservableObject {
    static let shared = PushManager()

    @Published var apnsTokenHex: String = ""
    @Published var voipTokenHex: String = ""
    @Published var gatewayBaseURL: String = UserDefaults.standard.string(forKey: "spike_apns_gateway_base") ?? ""
    @Published var registeredWakeupURL: String = UserDefaults.standard.string(forKey: "spike_push_url") ?? ""
    @Published var notificationsAuthorized = false

    private var voipRegistry: PKPushRegistry?
    weak var appModel: AppModel?

    private override init() {
        super.init()
    }

    func configure(model: AppModel) {
        self.appModel = model
        setupVoIPRegistry()
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                self.notificationsAuthorized = settings.authorizationStatus == .authorized
            }
        }
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in
                self.notificationsAuthorized = granted
                if granted {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
    }

    private func setupVoIPRegistry() {
        guard voipRegistry == nil else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        voipRegistry = registry
    }

    func didRegisterAPNsToken(_ deviceToken: Data) {
        apnsTokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        if !gatewayBaseURL.isEmpty {
            Task { try? await registerWithGateway(baseURL: gatewayBaseURL) }
        }
    }

    /// Registers the iOS device's APNs & VoIP tokens with the Push Gateway (`POST /register`),
    /// then registers the returned opaque wake-up URL with `spike-relay` (`push_register`).
    func registerWithGateway(baseURL: String) async throws {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/register"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            throw BridgeError(message: "Invalid push gateway URL.")
        }
        let isLoopback = (host == "127.0.0.1" || host == "localhost" || host == "::1")
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw BridgeError(message: "Push gateway must use https:// (plain http:// is allowed on localhost only).")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "apns_token": apnsTokenHex,
            "voip_token": voipTokenHex,
            "bundle_id": Bundle.main.bundleIdentifier ?? "network.spike.connect",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BridgeError(message: "Push gateway rejected registration.")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let wakeupURL = json["wakeup_url"] as? String else {
            throw BridgeError(message: "Push gateway returned invalid response.")
        }

        _ = try await Bridge.shared.call("push_register", args: ["url": wakeupURL])
        gatewayBaseURL = trimmed
        registeredWakeupURL = wakeupURL
        UserDefaults.standard.set(trimmed, forKey: "spike_apns_gateway_base")
        UserDefaults.standard.set(wakeupURL, forKey: "spike_push_url")
    }

    func unregister() async throws {
        _ = try await Bridge.shared.call("push_unregister")
        registeredWakeupURL = ""
        UserDefaults.standard.removeObject(forKey: "spike_push_url")
    }
}

// MARK: - PKPushRegistryDelegate (VoIP PushKit -> CallKit)

extension PushManager: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            self.voipTokenHex = hex
            if !self.gatewayBaseURL.isEmpty {
                try? await self.registerWithGateway(baseURL: self.gatewayBaseURL)
            }
        }
    }

    nonisolated func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        // Apple requires every VoIP push to report an incoming CallKit call immediately.
        let dict = payload.dictionaryPayload
        let caller = (dict["caller"] as? String) ?? "Incoming Spike Call"
        let hasVideo = (dict["video"] as? Bool) ?? false
        let uuid = UUID()

        Task { @MainActor in
            CallManager.shared.reportIncomingVoIPCall(uuid: uuid, callerName: caller, hasVideo: hasVideo) {
                completion()
            }
            // Wake the Rust engine to fetch the encrypted call offer from the relay.
            await self.appModel?.syncNow()
        }
    }
}

/// UIApplicationDelegate adaptor capturing APNs device tokens cleanly in SwiftUI.
final class SpikeAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            PushManager.shared.didRegisterAPNsToken(deviceToken)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Expected on Simulator or when Push capability is not yet signed with a paid Apple team.
    }
}
