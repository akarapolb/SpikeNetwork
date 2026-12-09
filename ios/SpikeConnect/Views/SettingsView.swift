import SwiftUI

private struct PresenceShareDTO: Decodable {
    let receipts: Bool
    let online: Bool
    let typing: Bool
}

private struct BlockedUserDTO: Decodable, Identifiable {
    var id: String { owner }
    let owner: String
    let fingerprint: String
    let at: Int64
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var calls = CallManager.shared
    @ObservedObject private var push = PushManager.shared

    @State private var profileName = ""
    @State private var relayURL = ""
    @State private var relayTestResult: String?
    @State private var showEnableBioAlert = false
    @State private var bioPassphrase = ""
    @State private var showChangePassSheet = false

    @State private var shareReceipts = false
    @State private var shareOnline = false
    @State private var shareTyping = false
    @State private var pushGatewayURL = UserDefaults.standard.string(forKey: "spike_push_url") ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile") {
                    TextField("Display name (optional)", text: $profileName)
                    Button("Save display name") {
                        let name = profileName
                        model.run {
                            try await model.setProfileName(name)
                            model.showNotice("Display name updated.")
                        }
                    }
                    .disabled(model.busy)
                }

                Section {
                    TextField("wss://relay.example.com", text: $relayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(SpikeFont.mono(13.5))

                    Toggle("Allow plain ws:// (local dev only)", isOn: Binding(
                        get: { model.allowInsecureRelay },
                        set: { val in
                            model.run { try await model.setAllowInsecure(val) }
                        }
                    ))
                    .tint(SpikeColor.teal)

                    HStack(spacing: 12) {
                        Button("Save relay") {
                            let url = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.run {
                                try await model.setRelay(url: url)
                                model.showNotice("Relay updated.")
                            }
                        }
                        .disabled(relayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)

                        Spacer()

                        Button("Test connection") {
                            relayTestResult = nil
                            model.run {
                                relayTestResult = try await model.testRelay()
                            }
                        }
                        .disabled(model.busy)
                    }

                    if let result = relayTestResult {
                        Text(result)
                            .font(SpikeFont.regular(13))
                            .foregroundStyle(SpikeColor.teal)
                    }
                } header: {
                    Text("Relay server")
                } footer: {
                    Text("All messages are end-to-end encrypted before leaving this device; the relay sees only ciphertext.")
                }

                Section("Privacy & presence") {
                    Toggle("Read receipts", isOn: $shareReceipts)
                        .tint(SpikeColor.teal)
                        .onChange(of: shareReceipts) { _, _ in savePresence() }
                    Toggle("Online status", isOn: $shareOnline)
                        .tint(SpikeColor.teal)
                        .onChange(of: shareOnline) { _, _ in savePresence() }
                    Toggle("Typing indicator", isOn: $shareTyping)
                        .tint(SpikeColor.teal)
                        .onChange(of: shareTyping) { _, _ in savePresence() }

                    NavigationLink {
                        BlockedUsersView(model: model)
                    } label: {
                        Label("Blocked contacts", systemImage: "hand.raised")
                    }
                }

                Section("Security & backup") {
                    NavigationLink {
                        BackupExportView(model: model)
                    } label: {
                        Label("Encrypted backup", systemImage: "externaldrive.badge.checkmark")
                    }

                    if KeychainLock.isAvailable {
                        Toggle(isOn: Binding(
                            get: { model.biometryEnabled },
                            set: { enable in
                                if enable {
                                    bioPassphrase = ""
                                    showEnableBioAlert = true
                                } else {
                                    model.disableBiometry()
                                    model.showNotice("\(KeychainLock.biometryLabel) disabled.")
                                }
                            }
                        )) {
                            Label("Unlock with \(KeychainLock.biometryLabel)", systemImage: KeychainLock.biometryIcon)
                        }
                        .tint(SpikeColor.teal)
                    }

                    HStack {
                        Text("Auto-lock in background")
                        Spacer()
                        Text("\(AppModel.autoLockMinutes) min")
                            .foregroundStyle(SpikeColor.muted)
                    }

                    Button {
                        showChangePassSheet = true
                    } label: {
                        Label("Change passphrase", systemImage: "key")
                    }

                    Button(role: .destructive) {
                        Task { await model.lock() }
                    } label: {
                        Label("Lock Spike now", systemImage: "lock.fill")
                    }
                }

                Section("Calls") {
                    Toggle("Always relay calls (TURN only)", isOn: $calls.callsRelayOnly)
                        .tint(SpikeColor.teal)
                }

                Section {
                    HStack {
                        Text("Permission")
                        Spacer()
                        Text(push.notificationsAuthorized ? "Allowed" : "Not enabled")
                            .foregroundStyle(push.notificationsAuthorized ? SpikeColor.teal : SpikeColor.muted)
                    }

                    if !push.notificationsAuthorized {
                        Button("Enable Push Notifications") {
                            push.requestNotificationPermission()
                        }
                    }

                    if !push.apnsTokenHex.isEmpty {
                        LabeledContent("APNs token", value: String(push.apnsTokenHex.prefix(12)) + "…")
                            .font(SpikeFont.mono(12))
                    }
                    if !push.voipTokenHex.isEmpty {
                        LabeledContent("VoIP token", value: String(push.voipTokenHex.prefix(12)) + "…")
                            .font(SpikeFont.mono(12))
                    }

                    TextField("https://push.spike.network", text: $pushGatewayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(SpikeFont.mono(12.5))

                    HStack {
                        Button("Register gateway") {
                            let url = pushGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.run {
                                if url.contains("/apns/") {
                                    // Direct wake-up URL
                                    _ = try await Bridge.shared.call("push_register", args: ["url": url])
                                    UserDefaults.standard.set(url, forKey: "spike_push_url")
                                } else {
                                    // Gateway base URL: exchange APNs/VoIP tokens for opaque wake-up URL
                                    try await push.registerWithGateway(baseURL: url)
                                }
                                model.showNotice("Push wake-up registered.")
                            }
                        }
                        .disabled(pushGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)

                        Spacer()

                        Button("Unregister", role: .destructive) {
                            model.run {
                                try await push.unregister()
                                pushGatewayURL = ""
                                model.showNotice("Push unregistered.")
                            }
                        }
                        .disabled(model.busy)
                    }
                } header: {
                    Text("Push notifications (APNs & VoIP)")
                } footer: {
                    Text("Enter your APNs Push Gateway base URL (deploy/apns-gateway) to exchange Apple tokens for an opaque wake-up URL. The relay never sees your Apple token or message content.")
                }

                Section("About") {
                    HStack {
                        Text("App")
                        Spacer()
                        Text("Spike Connect \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0")")
                            .foregroundStyle(SpikeColor.muted)
                    }
                    HStack {
                        Text("Engine")
                        Spacer()
                        Text("Rust spike-app · Olm + MLS")
                            .font(SpikeFont.mono(12.5))
                            .foregroundStyle(SpikeColor.muted)
                    }
                }
            }
            .navigationTitle("Settings")
            .task {
                if let ov = model.overview {
                    if profileName.isEmpty { profileName = ov.me.name }
                    if relayURL.isEmpty { relayURL = ov.relay }
                }
                if let p = try? await Bridge.shared.decode(PresenceShareDTO.self, command: "presence_share") {
                    shareReceipts = p.receipts
                    shareOnline = p.online
                    shareTyping = p.typing
                }
            }
            .alert("Enable \(KeychainLock.biometryLabel)", isPresented: $showEnableBioAlert) {
                SecureField("Passphrase", text: $bioPassphrase)
                Button("Save") {
                    let p = bioPassphrase
                    bioPassphrase = ""
                    model.run {
                        _ = try await Bridge.shared.call("unlock", args: ["passphrase": p])
                        try KeychainLock.save(passphrase: p)
                        model.biometryEnabled = true
                        model.showNotice("\(KeychainLock.biometryLabel) enabled.")
                    }
                }
                Button("Cancel", role: .cancel) {
                    bioPassphrase = ""
                }
            } message: {
                Text("Enter your passphrase once to store it in this device's Keychain.")
            }
            .sheet(isPresented: $showChangePassSheet) {
                ChangePassphraseSheet(model: model)
            }
        }
    }

    private func savePresence() {
        let r = shareReceipts
        let o = shareOnline
        let t = shareTyping
        Task {
            _ = try? await Bridge.shared.call("set_presence_share", args: [
                "receipts": r,
                "online": o,
                "typing": t,
            ])
        }
    }
}

private struct BlockedUsersView: View {
    @ObservedObject var model: AppModel
    @State private var blocked: [BlockedUserDTO] = []

    var body: some View {
        List {
            if blocked.isEmpty {
                Text("No blocked contacts.")
                    .foregroundStyle(SpikeColor.muted)
            } else {
                ForEach(blocked) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.fingerprint)
                                .font(SpikeFont.mono(12.5))
                            Text("Blocked \(TimeFormat.listTime(item.at))")
                                .font(SpikeFont.regular(12))
                                .foregroundStyle(SpikeColor.muted)
                        }
                        Spacer()
                        Button("Unblock") {
                            model.run {
                                _ = try await Bridge.shared.call("unblock", args: ["owner": item.owner])
                                await loadBlocked()
                                model.showNotice("Unblocked.")
                            }
                        }
                        .font(SpikeFont.medium(13.5))
                    }
                }
            }
        }
        .navigationTitle("Blocked")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadBlocked() }
    }

    private func loadBlocked() async {
        if let list = try? await Bridge.shared.decode([BlockedUserDTO].self, command: "blocked") {
            blocked = list
        }
    }
}

private struct ChangePassphraseSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var oldPass = ""
    @State private var newPass = ""
    @State private var confirmPass = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Current passphrase") {
                    SecureField("Current passphrase", text: $oldPass)
                }
                Section("New passphrase (at least 10 characters)") {
                    SecureField("New passphrase", text: $newPass)
                    SecureField("Repeat new passphrase", text: $confirmPass)
                }
            }
            .navigationTitle("Change passphrase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let old = oldPass
                        let next = newPass
                        model.run {
                            _ = try await Bridge.shared.call("change_passphrase", args: [
                                "old": old,
                                "new": next,
                            ])
                            if model.biometryEnabled {
                                try? KeychainLock.save(passphrase: next)
                            }
                            model.showNotice("Passphrase updated.")
                            dismiss()
                        }
                    }
                    .disabled(oldPass.isEmpty || newPass.count < 10 || newPass != confirmPass || model.busy)
                }
            }
        }
    }
}
