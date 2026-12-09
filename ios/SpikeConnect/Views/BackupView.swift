import SwiftUI
import UniformTypeIdentifiers

struct BackupStatusDTO: Decodable, Sendable {
    let last_ms: Int64?
    let stale: Bool
    let reason: String?
}

struct BackupSummaryDTO: Decodable, Sendable {
    let created_ms: Int64
    let contacts: Int
    let groups: Int
    let messages: Int
    let relay: String
}

/// Export a sealed encrypted backup file from Settings (ADR 0029).
struct BackupExportView: View {
    @ObservedObject var model: AppModel

    @State private var status: BackupStatusDTO?
    @State private var backupKey = ""
    @State private var includeHistory = true
    @State private var exportedURL: URL?

    var body: some View {
        Form {
            if let s = status {
                Section("Status") {
                    HStack {
                        Text("Last backup")
                        Spacer()
                        if let ms = s.last_ms {
                            Text(TimeFormat.listTime(ms))
                                .foregroundStyle(SpikeColor.muted)
                        } else {
                            Text("Never")
                                .foregroundStyle(SpikeColor.amberText)
                        }
                    }
                    if s.stale, let reason = s.reason, !reason.isEmpty {
                        Label(reason, systemImage: "exclamationmark.triangle")
                            .font(SpikeFont.regular(13))
                            .foregroundStyle(SpikeColor.amberText)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Backup recovery key")
                        .font(SpikeFont.medium(13.5))
                    TextField("Enter a passphrase or generate one", text: $backupKey)
                        .font(SpikeFont.mono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                HStack {
                    Button("Generate key") {
                        model.run {
                            backupKey = try await Bridge.shared.str("backup_new_key")
                        }
                    }
                    .foregroundStyle(SpikeColor.teal)

                    Spacer()

                    if !backupKey.isEmpty {
                        Button("Copy key") {
                            SecureClipboard.copySensitive(backupKey, expiresIn: 120)
                            model.showNotice("Recovery key copied (local clipboard only, expires in 2 min).")
                        }
                    }
                }

                Toggle("Include message history", isOn: $includeHistory)
                    .tint(SpikeColor.teal)
            } header: {
                Text("Create encrypted backup")
            } footer: {
                Text("The backup file is encrypted with this recovery key (Argon2id + XChaCha20-Poly1305). Keep the key separate from the file.")
            }

            Section {
                SpikePrimaryButton(
                    title: model.busy ? "Sealing backup…" : "Export backup file",
                    icon: "square.and.arrow.up",
                    disabled: backupKey.trimmingCharacters(in: .whitespacesAndNewlines).count < 10 || model.busy
                ) {
                    let key = backupKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let hist = includeHistory
                    model.run {
                        let ts = Int(Date().timeIntervalSince1970)
                        let out = FileManager.default.temporaryDirectory
                            .appendingPathComponent("spike-backup-\(ts).spikebackup")
                        let saved = try await Bridge.shared.str("backup_export", args: [
                            "passphrase": key,
                            "history": hist,
                            "path": out.path,
                        ])
                        exportedURL = URL(fileURLWithPath: saved)
                        status = try? await Bridge.shared.decode(BackupStatusDTO.self, command: "backup_status")
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            status = try? await Bridge.shared.decode(BackupStatusDTO.self, command: "backup_status")
        }
        .sheet(isPresented: Binding(
            get: { exportedURL != nil },
            set: { if !$0 { exportedURL = nil } }
        )) {
            if let url = exportedURL {
                ShareSheet(items: [url])
            }
        }
    }
}

/// Restore an identity from a sealed backup file during initial onboarding (ADR 0029).
struct BackupRestoreSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var pickedFileURL: URL?
    @State private var pickedFileName = ""
    @State private var showFileImporter = false
    @State private var backupPassphrase = ""
    @State private var summary: BackupSummaryDTO?
    @State private var newPassphrase = ""
    @State private var confirmPassphrase = ""
    @State private var relayOverride = ""

    var body: some View {
        NavigationStack {
            Form {
                if let s = summary {
                    Section("Backup contents") {
                        LabeledContent("Contacts", value: "\(s.contacts)")
                        LabeledContent("Groups", value: "\(s.groups)")
                        LabeledContent("Messages", value: "\(s.messages)")
                        LabeledContent("Relay", value: s.relay)
                    }

                    Section("Choose new passphrase for this iPhone") {
                        SecureField("At least 10 characters", text: $newPassphrase)
                        SecureField("Repeat passphrase", text: $confirmPassphrase)
                        TextField("Relay URL (optional override)", text: $relayOverride)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Section {
                        let ok = newPassphrase.count >= 10 && newPassphrase == confirmPassphrase
                        SpikePrimaryButton(
                            title: model.busy ? "Restoring…" : "Restore identity",
                            disabled: !ok || model.busy
                        ) {
                            let pass = newPassphrase
                            let relay = relayOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.run {
                                var a: [String: Any] = ["passphrase": pass]
                                if !relay.isEmpty { a["relay"] = relay }
                                _ = try await Bridge.shared.call("backup_restore", args: a)
                                await model.loadStatus()
                                model.showNotice("Identity restored.")
                                dismiss()
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                } else {
                    Section("1. Choose backup file") {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label(
                                pickedFileName.isEmpty ? "Select .spikebackup file" : pickedFileName,
                                systemImage: "doc.badge.plus"
                            )
                        }
                    }

                    Section("2. Enter backup recovery key") {
                        SecureField("Backup key / passphrase", text: $backupPassphrase)
                            .font(SpikeFont.mono(13))
                    }

                    Section {
                        SpikePrimaryButton(
                            title: model.busy ? "Decrypting…" : "Inspect backup",
                            disabled: pickedFileURL == nil || backupPassphrase.isEmpty || model.busy
                        ) {
                            guard let fileURL = pickedFileURL else { return }
                            let pass = backupPassphrase
                            model.run {
                                let opened = try await Bridge.shared.decode(
                                    BackupSummaryDTO.self,
                                    command: "backup_open",
                                    args: ["path": fileURL.path, "passphrase": pass]
                                )
                                summary = opened
                                relayOverride = opened.relay
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
            }
            .navigationTitle("Restore from backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        Task { _ = try? await Bridge.shared.call("backup_cancel") }
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("restore-\(UUID().uuidString)-\(url.lastPathComponent)")
                    do {
                        try FileManager.default.copyItem(at: url, to: tmp)
                        pickedFileURL = tmp
                        pickedFileName = url.lastPathComponent
                    } catch {
                        model.showNotice(error.localizedDescription)
                    }
                case .failure(let err):
                    model.showNotice(err.localizedDescription)
                }
            }
        }
    }
}
