import SwiftUI

struct AddContactSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var model: AppModel

    @State private var mode = 0 // 0 = My Code, 1 = Add Contact, 2 = Invite Link
    @State private var name = ""
    @State private var cardOrLink = ""
    @State private var qrMatrix: QRMatrix?
    @State private var generatedInvite: String?
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Picker("Mode", selection: $mode) {
                        Text("My Code").tag(0)
                        Text("Add").tag(1)
                        Text("Invite").tag(2)
                    }
                    .pickerStyle(.segmented)

                    if mode == 0 {
                        myCodeSection
                    } else if mode == 1 {
                        pasteContactSection
                    } else {
                        inviteLinkSection
                    }
                }
                .padding(20)
            }
            .background(SpikeColor.bg)
            .navigationTitle("Add a contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if let card = model.overview?.me.card, !card.isEmpty {
                    qrMatrix = try? await Bridge.shared.decode(QRMatrix.self, command: "qr_matrix", args: ["text": card])
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(
                    title: "Scan QR code",
                    subtitle: "Point at someone's Spike device card or invite QR."
                ) { scanned in
                    cardOrLink = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
                    mode = 1
                }
            }
        }
    }

    @ViewBuilder
    private var myCodeSection: some View {
        if verticalSizeClass == .compact {
            // Side-by-side QR + safety number & actions in phone landscape
            HStack(alignment: .center, spacing: 24) {
                if let qr = qrMatrix {
                    QRMatrixView(matrix: qr)
                        .frame(width: 196, height: 196)
                } else {
                    ProgressView()
                        .frame(width: 196, height: 196)
                }

                if let me = model.overview?.me {
                    VStack(spacing: 12) {
                        VStack(spacing: 4) {
                            Text("Your safety number")
                                .font(SpikeFont.medium(12.5))
                                .foregroundStyle(SpikeColor.muted)
                            Text(me.fingerprint)
                                .font(SpikeFont.monoMedium(12.5))
                                .foregroundStyle(SpikeColor.text)
                                .multilineTextAlignment(.center)
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 12).fill(SpikeColor.subtle))
                        }
                        SpikePrimaryButton(title: "Copy my card", icon: "doc.on.doc") {
                            UIPasteboard.general.string = me.card
                            model.showNotice("Device card copied.")
                        }
                        ShareLink(item: me.card) {
                            Label("Share device card", systemImage: "square.and.arrow.up")
                                .font(SpikeFont.medium(14.5))
                                .foregroundStyle(SpikeColor.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .stroke(SpikeColor.borderStrong, lineWidth: 1)
                                )
                        }
                    }
                    .frame(maxWidth: 340)
                }
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 16) {
                if let qr = qrMatrix {
                    QRMatrixView(matrix: qr)
                        .frame(maxWidth: 240)
                } else {
                    ProgressView()
                        .frame(height: 180)
                }

                if let me = model.overview?.me {
                    VStack(spacing: 6) {
                        Text("Your safety number")
                            .font(SpikeFont.medium(13))
                            .foregroundStyle(SpikeColor.muted)
                        Text(me.fingerprint)
                            .font(SpikeFont.monoMedium(13))
                            .foregroundStyle(SpikeColor.text)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 12).fill(SpikeColor.subtle))
                    }

                    HStack(spacing: 10) {
                        SpikePrimaryButton(title: "Copy my card", icon: "doc.on.doc") {
                            UIPasteboard.general.string = me.card
                            model.showNotice("Device card copied.")
                        }
                    }

                    ShareLink(item: me.card) {
                        Label("Share device card", systemImage: "square.and.arrow.up")
                            .font(SpikeFont.medium(15))
                            .foregroundStyle(SpikeColor.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )
                    }
                }
            }
        }
    }

    private var pasteContactSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paste someone's device card or a spikeinvite1: link.")
                .font(SpikeFont.regular(14))
                .foregroundStyle(SpikeColor.muted)

            VStack(alignment: .leading, spacing: 6) {
                Text("Name")
                    .font(SpikeFont.medium(14))
                TextField("e.g. Alice", text: $name)
                    .textInputAutocapitalization(.words)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(SpikeColor.borderStrong, lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Card or invite link")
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
                        if let clip = UIPasteboard.general.string {
                            cardOrLink = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .font(SpikeFont.medium(13))
                    .foregroundStyle(SpikeColor.teal)
                    .padding(.leading, 8)
                }

                TextEditor(text: $cardOrLink)
                    .font(SpikeFont.mono(12.5))
                    .frame(minHeight: 110)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(SpikeColor.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )
                    )
            }

            let trimmed = cardOrLink.trimmingCharacters(in: .whitespacesAndNewlines)
            let isInvite = trimmed.hasPrefix("spikeinvite1:")
            let canSubmit = !trimmed.isEmpty && (isInvite || !name.trimmingCharacters(in: .whitespaces).isEmpty)

            SpikePrimaryButton(
                title: isInvite ? "Accept invite link" : "Add contact",
                disabled: !canSubmit || model.busy
            ) {
                let contactName = name.trimmingCharacters(in: .whitespaces)
                model.run {
                    if isInvite {
                        try await model.redeemInvite(link: trimmed, name: contactName.isEmpty ? nil : contactName)
                    } else {
                        try await model.addContact(name: contactName, card: trimmed)
                    }
                    model.showNotice("Contact added.")
                    dismiss()
                }
            }
        }
    }

    private var inviteLinkSection: some View {
        VStack(spacing: 16) {
            Text("Create a single-use invite link stored on your relay. Share it out-of-band so someone can add you in one tap.")
                .font(SpikeFont.regular(14))
                .foregroundStyle(SpikeColor.muted)

            if let link = generatedInvite {
                Text(link)
                    .font(SpikeFont.mono(12))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(SpikeColor.subtle))

                SpikePrimaryButton(title: "Copy invite link", icon: "doc.on.doc") {
                    UIPasteboard.general.string = link
                    model.showNotice("Invite link copied.")
                }

                ShareLink(item: link) {
                    Label("Share link", systemImage: "square.and.arrow.up")
                        .font(SpikeFont.medium(15))
                        .foregroundStyle(SpikeColor.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(SpikeColor.borderStrong, lineWidth: 1)
                        )
                }
            } else {
                SpikePrimaryButton(title: model.busy ? "Creating link…" : "Create invite link", icon: "link", disabled: model.busy) {
                    model.run {
                        generatedInvite = try await model.createInvite()
                    }
                }
            }
        }
    }
}

struct ContactInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let contactName: String

    private var contact: Contact? {
        model.overview?.contacts.first(where: { $0.name == contactName })
    }

    var body: some View {
        NavigationStack {
            List {
                if let c = contact {
                    Section {
                        HStack(spacing: 14) {
                            AvatarView(text: c.name, size: 54, isAgent: c.agent)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(c.name)
                                        .font(SpikeFont.semibold(19))
                                    if c.verified {
                                        VerifiedBadge(size: 16)
                                    }
                                }
                                Text(c.verified ? "Verified identity" : "Not verified yet")
                                    .font(SpikeFont.regular(13.5))
                                    .foregroundStyle(c.verified ? SpikeColor.teal : SpikeColor.danger)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    Section("Safety number") {
                        Text(c.fingerprint)
                            .font(SpikeFont.monoMedium(13))
                            .textSelection(.enabled)
                            .padding(.vertical, 4)

                        if !c.verified || c.keyChanged > 0 {
                            SpikePrimaryButton(title: "Mark as verified", icon: "checkmark.seal", disabled: model.busy) {
                                model.run {
                                    try await model.markVerified(name: c.name, fingerprint: c.fingerprint)
                                    model.showNotice("\(c.name) verified.")
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        }
                    }

                    Section("Signed devices (\(c.deviceList.count))") {
                        if c.deviceList.isEmpty {
                            Text("\(c.devices) device\(c.devices == 1 ? "" : "s")")
                                .foregroundStyle(SpikeColor.muted)
                        } else {
                            ForEach(c.deviceList) { dev in
                                HStack {
                                    Image(systemName: "iphone")
                                        .foregroundStyle(SpikeColor.muted)
                                    Text(dev.id)
                                        .font(SpikeFont.mono(13))
                                    Spacer()
                                    if dev.lastHeard > 0 {
                                        Text(TimeFormat.listTime(dev.lastHeard))
                                            .font(SpikeFont.regular(12))
                                            .foregroundStyle(SpikeColor.muted)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Contact info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct MessageRequestsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    @State private var acceptNames: [String: String] = [:]

    var body: some View {
        NavigationStack {
            List {
                if model.requests.isEmpty {
                    Text("No pending message requests.")
                        .foregroundStyle(SpikeColor.muted)
                } else {
                    ForEach(model.requests) { req in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(req.name.isEmpty ? "Unknown sender" : req.name)
                                    .font(SpikeFont.semibold(16))
                                Spacer()
                                Text(TimeFormat.listTime(req.received))
                                    .font(SpikeFont.regular(12))
                                    .foregroundStyle(SpikeColor.muted)
                            }
                            Text(req.fingerprint)
                                .font(SpikeFont.mono(11))
                                .foregroundStyle(SpikeColor.muted)

                            ForEach(req.held) { msg in
                                Text(msg.body)
                                    .font(SpikeFont.regular(14))
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(SpikeColor.subtle))
                            }

                            TextField("Save contact as…", text: Binding(
                                get: { acceptNames[req.id] ?? req.name },
                                set: { acceptNames[req.id] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)

                            HStack(spacing: 8) {
                                SpikeOutlineButton(title: "Accept", small: true, disabled: model.busy) {
                                    let chosen = (acceptNames[req.id] ?? req.name).trimmingCharacters(in: .whitespaces)
                                    let finalName = chosen.isEmpty ? String(req.fingerprint.prefix(12)) : chosen
                                    model.run {
                                        try await model.acceptRequest(id: req.id, name: finalName)
                                        model.showNotice("Added \(finalName).")
                                    }
                                }
                                SpikeOutlineButton(title: "Decline", small: true, disabled: model.busy) {
                                    model.run { try await model.declineRequest(id: req.id) }
                                }
                                SpikeOutlineButton(title: "Block", danger: true, small: true, disabled: model.busy) {
                                    model.run { try await model.blockRequest(id: req.id) }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .navigationTitle("Message requests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
