import SwiftUI

@main
struct SpikeConnectApp: App {
    @UIApplicationDelegateAdaptor(SpikeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AppModel()
    @StateObject private var calls = CallManager.shared

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView(model: model, calls: calls)

                if scenePhase == .inactive && model.status == .ready && calls.ui == nil {
                    AppSwitcherCoverView()
                        .transition(.opacity)
                }
            }
            .background(SpikeColor.bg.ignoresSafeArea())
            .tint(SpikeColor.accent)
            .task {
                CallManager.shared.attach(model: model)
                PushManager.shared.configure(model: model)
                #if DEBUG
                let isDemo = ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--demo-screen=") })
                if !isDemo {
                    await model.loadStatus()
                }
                #else
                await model.loadStatus()
                #endif
            }
            .onChange(of: scenePhase) { _, newPhase in
                model.handleScenePhase(newPhase)
            }
            .onOpenURL { url in
                if url.absoluteString.hasPrefix("spikeinvite1:") {
                    model.run {
                        try await model.redeemInvite(link: url.absoluteString, name: nil)
                        model.showNotice("Contact added from invite link.")
                    }
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { calls.ui != nil },
                set: { if !$0 { calls.hangup() } }
            )) {
                CallView(calls: calls)
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var calls: CallManager

    #if DEBUG
    private var demoScreen: String? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--demo-screen=") {
                return String(arg.dropFirst("--demo-screen=".count))
            }
        }
        return nil
    }
    @State private var demoReady = false
    #endif

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                #if DEBUG
                if let demo = demoScreen {
                    demoView(for: demo)
                        .task { await prepareDemo(screen: demo) }
                } else {
                    productionContent
                }
                #else
                productionContent
                #endif
            }

            if let notice = model.notice {
                NoticeToast(text: notice) {
                    model.notice = nil
                }
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.notice)
    }

    @ViewBuilder
    private var productionContent: some View {
        switch model.status {
        case .loading:
            VStack(spacing: 16) {
                SpikeMarkView(size: 64)
                ProgressView()
                    .tint(SpikeColor.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SpikeColor.bg)

        case .new, .locked:
            GateView(model: model)

        case .ready:
            MainTabView(model: model)
        }
    }

    #if DEBUG
    @ViewBuilder
    private func demoView(for screen: String) -> some View {
        if !demoReady {
            VStack(spacing: 16) {
                SpikeMarkView(size: 64)
                ProgressView()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SpikeColor.bg)
        } else {
            switch screen {
            case "gate-create":
                GateView(model: model)
            case "gate-faceid":
                GateView(model: model)
            case "chats", "chats-split", "agents", "devices", "settings":
                MainTabView(model: model)
            case "conversation":
                NavigationStack {
                    ConversationView(model: model, target: .direct("Alice"))
                }
            case "add-contact":
                AddContactSheet(model: model)
            case "backup":
                NavigationStack {
                    BackupExportView(model: model)
                }
            case "call":
                CallView(calls: calls)
            default:
                MainTabView(model: model)
            }
        }
    }

    private func prepareDemo(screen: String) async {
        guard !demoReady else { return }
        if ProcessInfo.processInfo.arguments.contains("--demo-landscape"),
           let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
            try? await Task.sleep(for: .milliseconds(350))
        }
        if screen == "gate-create" {
            model.status = .new
            demoReady = true
            return
        }
        if screen == "gate-faceid" {
            model.status = .locked
            model.biometryEnabled = true
            demoReady = true
            return
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spike-ios-screenshots", isDirectory: true)
        Bridge.shared.close()
        try? Bridge.shared.ensureOpen(customDirectory: dir)

        let pass = "spike-demo-passphrase-2026"
        if let st = try? await Bridge.shared.decode(AppStatusDTO.self, command: "app_status") {
            if !st.exists {
                _ = try? await Bridge.shared.call("create_identity", args: ["passphrase": pass])
                _ = try? await Bridge.shared.call("set_profile_name", args: ["name": "Akarapol"])
                _ = try? await Bridge.shared.call("set_allow_insecure", args: ["allow": true])
                _ = try? await Bridge.shared.call("set_relay", args: ["url": "ws://127.0.0.1:8787"])

                // Add live local CLI peer Alice if card file was provided
                if let card = try? String(contentsOfFile: "/tmp/spike-alice-card.txt", encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !card.isEmpty {
                    _ = try? await Bridge.shared.call("add_contact", args: ["name": "Alice", "card": card])
                    if let ov = try? await Bridge.shared.obj("overview"),
                       let alice = ModelParser.parseOverview(ov).contacts.first(where: { $0.name == "Alice" }) {
                        _ = try? await Bridge.shared.call("mark_verified", args: ["name": "Alice", "fingerprint": alice.fingerprint])
                    }
                    _ = try? await Bridge.shared.call("send", args: ["name": "Alice", "text": "Hi Alice! Testing Spike Connect on iOS."])
                    _ = try? await Bridge.shared.call("send", args: ["name": "Alice", "text": "All messages are E2EE with Olm Double Ratchet + MLS groups."])
                    _ = try? await Bridge.shared.call("group_create", args: [
                        "name": "Spike Core Team",
                        "members": ["Alice"],
                        "any_can_add": false,
                        "history_week": true,
                    ])
                }
            } else if !st.unlocked {
                _ = try? await Bridge.shared.call("unlock", args: ["passphrase": pass])
            }
        }

        model.status = .ready
        model.relayOk = true
        model.notice = nil
        await model.refresh()

        switch screen {
        case "chats": model.tab = .chats
        case "chats-split":
            model.tab = .chats
            model.openChat(.direct("Alice"))
            try? await Task.sleep(for: .milliseconds(400))
        case "agents": model.tab = .agents
        case "devices": model.tab = .devices
        case "settings": model.tab = .settings
        case "conversation":
            model.openChat(.direct("Alice"))
            try? await Task.sleep(for: .milliseconds(400))
        case "call":
            calls.setDemoUI(CallUIState(
                callId: "demo-call",
                name: "Alice",
                incoming: false,
                status: "connected",
                connectedAt: Date().addingTimeInterval(-83),
                muted: false,
                speakerOn: true,
                code: "4821",
                verified: true,
                video: false
            ))
        default:
            break
        }
        demoReady = true
    }
    #endif
}
