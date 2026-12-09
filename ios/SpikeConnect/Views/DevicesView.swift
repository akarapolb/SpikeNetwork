import SwiftUI

struct DevicesView: View {
    @ObservedObject var model: AppModel

    @State private var confirmRemoveId: String?
    @State private var showLinkExisting = false
    @State private var showLinkNew = false

    var body: some View {
        NavigationStack {
            List {
                if let me = model.overview?.me {
                    Section("Your identity") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Owner safety number")
                                .font(SpikeFont.medium(13))
                                .foregroundStyle(SpikeColor.muted)
                            Text(me.fingerprint)
                                .font(SpikeFont.monoMedium(12.5))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)

                        HStack {
                            Text("Device list version")
                            Spacer()
                            Text("v\(me.listVersion)")
                                .font(SpikeFont.mono(13.5))
                                .foregroundStyle(SpikeColor.muted)
                        }
                    }

                    Section("Device linking") {
                        NavigationLink {
                            OwnNotesView(model: model)
                        } label: {
                            Label("Notes & files to my devices", systemImage: "note.text")
                        }
                        if me.approver {
                            Button {
                                showLinkExisting = true
                            } label: {
                                Label("Link another device", systemImage: "plus.circle")
                            }
                        }
                        Button {
                            showLinkNew = true
                        } label: {
                            Label("Link this device to an existing identity", systemImage: "qrcode")
                        }
                    }

                    Section("Signed devices (\(me.deviceList.count))") {
                        ForEach(me.deviceList) { dev in
                            HStack(spacing: 12) {
                                Image(systemName: dev.isThis ? "iphone" : "laptopcomputer")
                                    .font(.system(size: 18))
                                    .foregroundStyle(dev.isThis ? SpikeColor.teal : SpikeColor.muted)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(dev.id)
                                            .font(SpikeFont.monoMedium(14))
                                        if dev.isThis {
                                            SpikeTag(text: "This device", kind: .teal)
                                        }
                                        if dev.approver {
                                            SpikeTag(text: "Approver", kind: .neutral)
                                        }
                                    }
                                }

                                Spacer()

                                if !dev.isThis {
                                    Button("Remove", role: .destructive) {
                                        confirmRemoveId = dev.id
                                    }
                                    .font(SpikeFont.medium(13))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Devices")
            .refreshable {
                await model.syncNow()
            }
            .sheet(isPresented: $showLinkExisting) {
                LinkExistingDeviceSheet(model: model)
            }
            .sheet(isPresented: $showLinkNew) {
                LinkNewDeviceSheet(model: model)
            }
            .confirmationDialog(
                "Remove this device from your identity?",
                isPresented: Binding(
                    get: { confirmRemoveId != nil },
                    set: { if !$0 { confirmRemoveId = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let id = confirmRemoveId {
                    Button("Remove \(id)", role: .destructive) {
                        confirmRemoveId = nil
                        model.run {
                            try await model.removeDevice(id: id)
                            model.showNotice("Device removed.")
                        }
                    }
                }
            }
        }
    }
}

/// Existing approver device enters the new device's link code and confirms the safety code.
private struct LinkExistingDeviceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var linkCode = ""
    @State private var safetyCode: String?
    @State private var historyChoice = "recent"
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let safety = safetyCode {
                        Text("Compare safety code")
                            .font(SpikeFont.semibold(22))
                        Text("Make sure both devices show the exact same code before copying your identity.")
                            .font(SpikeFont.regular(14))
                            .foregroundStyle(SpikeColor.muted)

                        Text(safety)
                            .font(SpikeFont.monoMedium(28))
                            .tracking(3)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 22)
                            .background(RoundedRectangle(cornerRadius: 16).fill(SpikeColor.subtle))

                        Picker("History to copy", selection: $historyChoice) {
                            Text("Last 30 days").tag("recent")
                            Text("All history").tag("all")
                            Text("No history").tag("none")
                        }
                        .pickerStyle(.segmented)

                        SpikePrimaryButton(title: model.busy ? "Linking…" : "Codes match — Link device", disabled: model.busy) {
                            model.run {
                                _ = try await Bridge.shared.call("link_finish", args: [
                                    "history": historyChoice,
                                    "days": 30,
                                ])
                                await model.refresh()
                                model.showNotice("Device linked.")
                                dismiss()
                            }
                        }

                        SpikeOutlineButton(title: "Cancel", danger: true) {
                            model.run { _ = try? await Bridge.shared.call("link_cancel") }
                            dismiss()
                        }
                    } else {
                        Text("Enter the link code shown on the new device.")
                            .font(SpikeFont.regular(14))
                            .foregroundStyle(SpikeColor.muted)

                        HStack {
                            Text("Link code")
                                .font(SpikeFont.medium(14))
                            Spacer()
                            Button {
                                showScanner = true
                            } label: {
                                Label("Scan QR", systemImage: "qrcode.viewfinder")
                            }
                            .font(SpikeFont.medium(13))
                            .foregroundStyle(SpikeColor.teal)
                            Button("Paste") {
                                if let s = UIPasteboard.general.string {
                                    linkCode = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .font(SpikeFont.medium(13))
                            .foregroundStyle(SpikeColor.teal)
                            .padding(.leading, 8)
                        }

                        TextEditor(text: $linkCode)
                            .font(SpikeFont.mono(12.5))
                            .frame(minHeight: 100)
                            .padding(8)
                            .scrollContentBackground(.hidden)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )

                        SpikePrimaryButton(
                            title: model.busy ? "Connecting…" : "Continue",
                            disabled: linkCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy
                        ) {
                            let code = linkCode.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.run {
                                safetyCode = try await Bridge.shared.str("link_begin", args: ["code": code])
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(SpikeColor.bg)
            .navigationTitle("Link another device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        model.run { _ = try? await Bridge.shared.call("link_cancel") }
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(
                    title: "Scan link code",
                    subtitle: "Point at the QR code shown on the new device."
                ) { scanned in
                    linkCode = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }
}

/// New device shows a link code + QR, waits for the existing device, shows the safety code, then receives the bundle.
private struct LinkNewDeviceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var offerCode: String?
    @State private var qrMatrix: QRMatrix?
    @State private var safetyCode: String?
    @State private var stageText = "Starting…"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let safety = safetyCode {
                        Text("Verify safety code")
                            .font(SpikeFont.semibold(22))
                        Text("Confirm this matches your main device, then tap Receive to copy your identity.")
                            .font(SpikeFont.regular(14))
                            .foregroundStyle(SpikeColor.muted)
                            .multilineTextAlignment(.center)

                        Text(safety)
                            .font(SpikeFont.monoMedium(28))
                            .tracking(3)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 22)
                            .background(RoundedRectangle(cornerRadius: 16).fill(SpikeColor.subtle))

                        SpikePrimaryButton(title: model.busy ? "Receiving…" : "Codes match — Receive", disabled: model.busy) {
                            model.run {
                                _ = try await Bridge.shared.call("link_receive")
                                await model.refresh()
                                model.showNotice("Linked to your identity.")
                                dismiss()
                            }
                        }
                    } else if let code = offerCode {
                        if let qr = qrMatrix {
                            QRMatrixView(matrix: qr)
                                .frame(maxWidth: 220)
                        }

                        Text(stageText)
                            .font(SpikeFont.medium(14))
                            .foregroundStyle(SpikeColor.teal)

                        Text(code)
                            .font(SpikeFont.mono(11.5))
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12).fill(SpikeColor.subtle))

                        SpikeOutlineButton(title: "Copy link code", icon: "doc.on.doc") {
                            SecureClipboard.copySensitive(code, expiresIn: 120)
                            model.showNotice("Link code copied (local only, expires in 2 min).")
                        }
                    } else {
                        ProgressView(stageText)
                            .padding(.vertical, 40)
                    }
                }
                .padding(20)
            }
            .background(SpikeColor.bg)
            .navigationTitle("Link this device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        Task { _ = try? await Bridge.shared.call("link_cancel") }
                        dismiss()
                    }
                }
            }
            .task {
                model.stopListener()
                do {
                    let code = try await Bridge.shared.str("link_offer")
                    offerCode = code
                    stageText = "Waiting for your existing device…"
                    qrMatrix = try? await Bridge.shared.decode(QRMatrix.self, command: "qr_matrix", args: ["text": code])
                    let safety = try await Bridge.shared.str("link_wait")
                    safetyCode = safety
                } catch let err as BridgeError {
                    model.showNotice(err.message)
                } catch {
                    // Cancelled on dismiss
                }
            }
            .onDisappear {
                Task { _ = try? await Bridge.shared.call("link_cancel") }
                model.startListener()
            }
        }
    }
}
