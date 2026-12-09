import Combine
import Foundation
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case chats = "Chats"
    case agents = "Agents"
    case devices = "Devices"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right"
        case .agents: return "sparkles"
        case .devices: return "laptopcomputer.and.iphone"
        case .settings: return "gearshape"
        }
    }
}

enum ChatTarget: Hashable, Identifiable {
    case direct(String)
    case group(String)

    var id: String {
        switch self {
        case .direct(let name): return "dm:\(name)"
        case .group(let id): return "grp:\(id)"
        }
    }
}

enum AppStatus: Equatable {
    case loading
    case new
    case locked
    case ready
}

/// Central observable state for the iOS app, mirroring `AppModel.kt` + Android's `Listener`.
@MainActor
final class AppModel: ObservableObject {
    static let autoLockMinutes = 2

    @Published var status: AppStatus = .loading
    @Published var overview: Overview?
    @Published var tab: MainTab = .chats
    @Published var activeChat: ChatTarget?
    @Published var messages: [Message] = []
    @Published var groupDetail: GroupDetail?
    @Published var requests: [MsgRequest] = []
    @Published var agents: AgentsState?

    @Published var relayOk: Bool?
    @Published var busy = false
    @Published var notice: String?

    @Published var biometryEnabled: Bool = KeychainLock.isEnabled
    @Published var allowInsecureRelay: Bool = UserDefaults.standard.bool(forKey: "spike_allow_insecure")

    private var listenerTask: Task<Void, Never>?
    private var autoLockTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    var waitingAgentCount: Int {
        agents?.requests.filter { $0.status == "waiting" }.count ?? 0
    }

    var totalUnreadCount: Int {
        let dm = overview?.contacts.reduce(0) { $0 + $1.unread } ?? 0
        let grp = overview?.groups.reduce(0) { $0 + $1.unread } ?? 0
        return dm + grp + (overview?.requests ?? 0)
    }

    func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && notice == text {
                notice = nil
            }
        }
    }

    /// Runs an async engine operation, surfacing errors cleanly as a toast/notice instead of crashing.
    func run(_ work: @escaping () async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do {
                try await work()
            } catch let err as BridgeError {
                showNotice(err.message)
            } catch {
                showNotice(error.localizedDescription)
            }
        }
    }

    // MARK: - Lifecycle & Status

    func loadStatus() async {
        do {
            try Bridge.shared.ensureOpen()
            let dto = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
            if dto.unlocked {
                status = .ready
                await applySavedRelayOptions()
                await refresh()
                startListener()
                CallManager.shared.startListening()
            } else if dto.exists {
                status = .locked
                stopListener()
                CallManager.shared.stopListening()
            } else {
                status = .new
                stopListener()
                CallManager.shared.stopListening()
            }
        } catch {
            showNotice(error.localizedDescription)
        }
    }

    private func applySavedRelayOptions() async {
        if allowInsecureRelay {
            _ = try? await Bridge.shared.call("set_allow_insecure", args: ["allow": true])
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            autoLockTask?.cancel()
            autoLockTask = nil
            if status == .ready {
                startListener()
                Task { await syncNow() }
            }
        case .background:
            stopListener()
            if status == .ready {
                autoLockTask?.cancel()
                autoLockTask = Task {
                    try? await Task.sleep(for: .seconds(Self.autoLockMinutes * 60))
                    if !Task.isCancelled && status == .ready {
                        await lock()
                    }
                }
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    // MARK: - Auth

    func createIdentity(passphrase: String, enableBiometry: Bool) async throws {
        _ = try await Bridge.shared.call("create_identity", args: ["passphrase": passphrase])
        if enableBiometry && KeychainLock.isAvailable {
            try? KeychainLock.save(passphrase: passphrase)
            biometryEnabled = KeychainLock.isEnabled
        }
        await loadStatus()
    }

    func unlock(passphrase: String, enableBiometry: Bool = false) async throws {
        _ = try await Bridge.shared.call("unlock", args: ["passphrase": passphrase])
        if enableBiometry && KeychainLock.isAvailable {
            try? KeychainLock.save(passphrase: passphrase)
            biometryEnabled = KeychainLock.isEnabled
        }
        await loadStatus()
    }

    func unlockWithBiometry() async {
        busy = true
        defer { busy = false }
        do {
            let pass = try await KeychainLock.readPassphrase()
            try await unlock(passphrase: pass)
        } catch let err as BridgeError {
            if err.message != "cancelled" {
                showNotice(err.message)
            }
        } catch {
            let msg = error.localizedDescription.lowercased()
            if !msg.contains("cancel") {
                showNotice(error.localizedDescription)
            }
        }
    }

    func lock() async {
        stopListener()
        CallManager.shared.stopListening()
        _ = try? await Bridge.shared.call("lock")
        overview = nil
        messages = []
        groupDetail = nil
        activeChat = nil
        agents = nil
        requests = []
        relayOk = nil
        await loadStatus()
    }

    func disableBiometry() {
        KeychainLock.delete()
        biometryEnabled = false
    }

    // MARK: - Refresh & Sync

    func refresh() async {
        guard status == .ready else { return }
        do {
            let ovObj = try await Bridge.shared.obj("overview")
            overview = ModelParser.parseOverview(ovObj)

            if let active = activeChat {
                switch active {
                case .direct(let name):
                    let arr = try await Bridge.shared.arr("conversation", args: ["name": name])
                    messages = ModelParser.parseMessages(arr)
                case .group(let id):
                    let grp = try await Bridge.shared.obj("group", args: ["id": id])
                    groupDetail = ModelParser.parseGroup(grp)
                    let arr = try await Bridge.shared.arr("group_conversation", args: ["id": id])
                    messages = ModelParser.parseMessages(arr)
                }
            }

            if let reqArr = try? await Bridge.shared.arr("message_requests") {
                requests = ModelParser.parseRequests(reqArr)
            }
            if let agObj = try? await Bridge.shared.obj("agents") {
                agents = ModelParser.parseAgents(agObj)
            }
        } catch let err as BridgeError {
            showNotice(err.message)
        } catch {
            // Keep UI quiet on transient refresh errors.
        }
    }

    func syncNow() async {
        guard status == .ready else { return }
        do {
            _ = try await Bridge.shared.obj("sync")
            relayOk = true
            await refresh()
        } catch {
            relayOk = false
        }
    }

    func openChat(_ target: ChatTarget?) {
        activeChat = target
        messages = []
        groupDetail = nil
        guard let target else { return }
        Task {
            await refresh()
            switch target {
            case .direct(let name):
                _ = try? await Bridge.shared.call("mark_read", args: ["name": name])
            case .group(let id):
                _ = try? await Bridge.shared.call("group_mark_read", args: ["id": id])
            }
            await refresh()
        }
    }

    // MARK: - Live Relay Listener

    func startListener() {
        guard status == .ready, listenerTask == nil else { return }
        listenerTask = Task { [weak self] in
            var failing = false
            while !Task.isCancelled {
                guard let self, self.status == .ready else { break }
                do {
                    let w = try await Bridge.shared.obj("listen_once", args: ["ms": 20_000])
                    if Task.isCancelled { break }
                    if failing {
                        failing = false
                        _ = try? await Bridge.shared.call("retry_outbox")
                    }
                    let hasInlineSync = w["sync"] != nil && !(w["sync"] is NSNull)
                    if !hasInlineSync {
                        _ = try await Bridge.shared.obj("sync")
                    }
                    self.relayOk = true
                    await self.refresh()
                } catch {
                    if Task.isCancelled { break }
                    self.relayOk = false
                    failing = true
                    try? await Task.sleep(for: .seconds(4))
                }
            }
        }
    }

    func stopListener() {
        listenerTask?.cancel()
        listenerTask = nil
    }

    // MARK: - Messaging

    func sendMessage(text: String, replyTo: String? = nil) async throws {
        guard let target = activeChat else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        switch target {
        case .direct(let name):
            var a: [String: Any] = ["name": name, "text": trimmed]
            if let replyTo { a["reply_to"] = replyTo }
            _ = try await Bridge.shared.call("send", args: a)
        case .group(let id):
            var a: [String: Any] = ["id": id, "text": trimmed]
            if let replyTo { a["reply_to"] = replyTo }
            _ = try await Bridge.shared.call("group_send", args: a)
        }
        await refresh()
    }

    func sendFile(fileURL: URL, fileName: String, caption: String = "") async throws {
        guard let target = activeChat else { return }
        switch target {
        case .direct(let name):
            _ = try await Bridge.shared.call("send_file", args: [
                "name": name,
                "path": fileURL.path,
                "file_name": fileName,
                "caption": caption,
            ])
        case .group(let id):
            _ = try await Bridge.shared.call("group_send_file", args: [
                "id": id,
                "path": fileURL.path,
                "file_name": fileName,
                "caption": caption,
            ])
        }
        await refresh()
    }

    func editMessage(id: String, text: String) async throws {
        _ = try await Bridge.shared.call("edit_message", args: ["id": id, "text": text])
        await refresh()
    }

    func deleteMessage(id: String) async throws {
        _ = try await Bridge.shared.call("delete_message", args: ["id": id])
        await refresh()
    }

    func react(messageId: String, emoji: String) async throws {
        _ = try await Bridge.shared.call("react", args: ["id": messageId, "emoji": emoji])
        await refresh()
    }

    func saveAttachment(messageId: String) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spike-attachments", isDirectory: true)
        let savedPath = try await Bridge.shared.str("save_attachment", args: [
            "id": messageId,
            "dir": dir.path,
        ])
        return URL(fileURLWithPath: savedPath)
    }

    // MARK: - Contacts, Invites & Requests

    func addContact(name: String, card: String) async throws {
        _ = try await Bridge.shared.call("add_contact", args: ["name": name, "card": card])
        await refresh()
    }

    func redeemInvite(link: String, name: String?) async throws {
        var a: [String: Any] = ["link": link]
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            a["name"] = name.trimmingCharacters(in: .whitespaces)
        }
        _ = try await Bridge.shared.call("redeem_invite", args: a)
        await refresh()
    }

    func createInvite() async throws -> String {
        try await Bridge.shared.str("create_invite")
    }

    func markVerified(name: String, fingerprint: String) async throws {
        _ = try await Bridge.shared.call("mark_verified", args: ["name": name, "fingerprint": fingerprint])
        await refresh()
    }

    func acceptRequest(id: String, name: String) async throws {
        _ = try await Bridge.shared.call("accept_request", args: ["id": id, "name": name])
        await refresh()
    }

    func declineRequest(id: String) async throws {
        _ = try await Bridge.shared.call("decline_request", args: ["id": id])
        await refresh()
    }

    func blockRequest(id: String) async throws {
        _ = try await Bridge.shared.call("block_request", args: ["id": id])
        await refresh()
    }

    // MARK: - Groups

    func createGroup(name: String, members: [String], anyCanAdd: Bool, historyWeek: Bool) async throws {
        _ = try await Bridge.shared.call("group_create", args: [
            "name": name,
            "members": members,
            "any_can_add": anyCanAdd,
            "history_week": historyWeek,
        ])
        await refresh()
    }

    func acceptGroup(id: String) async throws {
        _ = try await Bridge.shared.call("group_accept", args: ["id": id])
        await refresh()
    }

    func declineGroup(id: String) async throws {
        _ = try await Bridge.shared.call("group_decline", args: ["id": id])
        await refresh()
    }

    func leaveGroup(id: String) async throws {
        _ = try await Bridge.shared.call("group_leave", args: ["id": id])
        activeChat = nil
        await refresh()
    }

    // MARK: - Agents & Devices

    func decideAgent(id: String, approve: Bool) async throws {
        let msg = try await Bridge.shared.call("decide", args: ["id": id, "approve": approve]) as? String
        if let msg { showNotice(msg) }
        await refresh()
    }

    func revokeAgent(name: String) async throws {
        _ = try await Bridge.shared.call("revoke", args: ["name": name])
        await refresh()
    }

    func removeDevice(id: String) async throws {
        _ = try await Bridge.shared.call("remove_device", args: ["id": id])
        await refresh()
    }

    // MARK: - Settings

    func setRelay(url: String) async throws {
        _ = try await Bridge.shared.call("set_relay", args: ["url": url])
        await refresh()
        stopListener()
        startListener()
    }

    func setAllowInsecure(_ allow: Bool) async throws {
        _ = try await Bridge.shared.call("set_allow_insecure", args: ["allow": allow])
        allowInsecureRelay = allow
        UserDefaults.standard.set(allow, forKey: "spike_allow_insecure")
    }

    func testRelay() async throws -> String {
        let result = try await Bridge.shared.str("test_relay")
        relayOk = true
        return result
    }

    func setProfileName(_ name: String) async throws {
        _ = try await Bridge.shared.call("set_profile_name", args: ["name": name])
        await refresh()
    }
}
