import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ConversationView: View {
    @ObservedObject var model: AppModel
    let target: ChatTarget

    @State private var draft = ""
    @State private var replyingTo: Message?
    @State private var editingMessage: Message?
    @State private var showInfoSheet = false
    @State private var showFileImporter = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var shareFileURL: URL?

    private var contact: Contact? {
        guard case .direct(let name) = target else { return nil }
        return model.overview?.contacts.first(where: { $0.name == name })
    }

    private var title: String {
        switch target {
        case .direct(let name): return name
        case .group: return model.groupDetail?.name ?? "Group"
        }
    }

    private var subtitle: String {
        switch target {
        case .direct:
            guard let c = contact else { return "Encrypted" }
            let status = c.verified ? "Verified" : "Not verified"
            let devs = "\(c.devices) device\(c.devices == 1 ? "" : "s")"
            return "\(status) · \(devs)"
        case .group:
            guard let g = model.groupDetail else { return "Group chat" }
            return "\(g.members.count) member\(g.members.count == 1 ? "" : "s")\(g.large ? " · MLS" : "")"
        }
    }

    private var isGroupInvited: Bool {
        if case .group = target, model.groupDetail?.status == "invited" {
            return true
        }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if let c = contact, c.keyChanged > 0 {
                keyChangedBanner(c)
            }

            if isGroupInvited, let g = model.groupDetail {
                groupInviteBanner(g)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(model.messages.enumerated()), id: \.element.id) { idx, msg in
                            if idx == 0 || !TimeFormat.sameDay(model.messages[idx - 1].ts, msg.ts) {
                                Text(TimeFormat.dayLabel(msg.ts))
                                    .font(SpikeFont.medium(12))
                                    .foregroundStyle(SpikeColor.muted)
                                    .padding(.vertical, 8)
                            }
                            messageRow(msg)
                                .id(msg.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(SpikeColor.bg)
                .onChange(of: model.messages.last?.id) { _, lastId in
                    if let lastId {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                }
            }

            if !isGroupInvited {
                composerBar
            }
        }
        .background(SpikeColor.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showInfoSheet = true
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(title)
                                .font(SpikeFont.semibold(16))
                                .foregroundStyle(SpikeColor.text)
                                .lineLimit(1)
                            if contact?.verified == true {
                                VerifiedBadge(size: 13)
                            }
                        }
                        Text(subtitle)
                            .font(SpikeFont.regular(11.5))
                            .foregroundStyle(contact?.verified == false ? SpikeColor.danger : SpikeColor.muted)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if case .direct(let name) = target {
                    Button {
                        CallManager.shared.startCall(
                            to: name,
                            video: true,
                            verified: contact?.verified ?? false
                        )
                    } label: {
                        Image(systemName: "video")
                    }
                    .accessibilityLabel("Video call")

                    Button {
                        CallManager.shared.startCall(
                            to: name,
                            video: false,
                            verified: contact?.verified ?? false
                        )
                    } label: {
                        Image(systemName: "phone")
                    }
                    .accessibilityLabel("Voice call")
                }

                Button {
                    showInfoSheet = true
                } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel("Info")
            }
        }
        .task(id: target) {
            model.openChat(target)
        }
        .sheet(isPresented: $showInfoSheet) {
            switch target {
            case .direct(let name):
                ContactInfoSheet(model: model, contactName: name)
            case .group(let id):
                GroupInfoSheet(model: model, groupId: id)
            }
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ShareSheet(items: [url])
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            handleImportedFile(result)
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            selectedPhoto = nil
            handleSelectedPhoto(item)
        }
    }

    private func keyChangedBanner(_ c: Contact) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(c.name)'s safety number changed.")
                    .font(SpikeFont.semibold(12.5))
                    .foregroundStyle(SpikeColor.danger)
                Text("Usually a new device. Verify before trusting this chat.")
                    .font(SpikeFont.regular(12))
                    .foregroundStyle(SpikeColor.danger)
            }
            Spacer()
            SpikeOutlineButton(title: "Verify", small: true) {
                showInfoSheet = true
            }
        }
        .padding(12)
        .background(SpikeColor.redBg)
    }

    private func groupInviteBanner(_ g: GroupDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(g.invitedBy ?? "Someone") invited you to \(g.name)")
                .font(SpikeFont.semibold(14))
                .foregroundStyle(SpikeColor.amberText)
            HStack(spacing: 10) {
                SpikePrimaryButton(title: "Accept", disabled: model.busy) {
                    model.run { try await model.acceptGroup(id: g.id) }
                }
                SpikeOutlineButton(title: "Decline", danger: true, disabled: model.busy) {
                    model.run { try await model.declineGroup(id: g.id) }
                }
            }
        }
        .padding(14)
        .background(SpikeColor.amberBg)
    }

    @ViewBuilder
    private func messageRow(_ msg: Message) -> some View {
        HStack {
            if msg.out { Spacer(minLength: 48) }

            VStack(alignment: msg.out ? .trailing : .leading, spacing: 4) {
                if !msg.out, let sender = msg.from, case .group = target {
                    HStack(spacing: 4) {
                        Text(sender)
                            .font(SpikeFont.semibold(12))
                            .foregroundStyle(SpikeColor.muted)
                        if msg.fromVerified {
                            VerifiedBadge(size: 11)
                        }
                    }
                    .padding(.leading, 4)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if let quote = msg.reply {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quote.out ? "You" : (quote.from ?? "Reply"))
                                .font(SpikeFont.semibold(11.5))
                                .foregroundStyle(msg.out ? SpikeColor.onBubbleOut.opacity(0.8) : SpikeColor.teal)
                            Text(quote.deleted ? "Deleted message" : quote.text)
                                .font(SpikeFont.regular(12.5))
                                .foregroundStyle(msg.out ? SpikeColor.onBubbleOut.opacity(0.75) : SpikeColor.muted)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(msg.out ? SpikeColor.onBubbleOut.opacity(0.12) : SpikeColor.surface)
                        )
                    }

                    if let fileName = msg.fileName, !msg.deleted {
                        Button {
                            model.run {
                                let url = try await model.saveAttachment(messageId: msg.id)
                                shareFileURL = url
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 16))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(fileName)
                                        .font(SpikeFont.medium(13.5))
                                        .lineLimit(1)
                                    Text(TimeFormat.formatBytes(msg.fileSize))
                                        .font(SpikeFont.regular(11.5))
                                        .opacity(0.75)
                                }
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 15))
                            }
                            .foregroundStyle(msg.out ? SpikeColor.onBubbleOut : SpikeColor.text)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(msg.out ? SpikeColor.onBubbleOut.opacity(0.14) : SpikeColor.surface)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if msg.deleted {
                        Text("Message deleted")
                            .font(SpikeFont.regular(14).italic())
                            .foregroundStyle(msg.out ? SpikeColor.onBubbleOut.opacity(0.65) : SpikeColor.muted)
                    } else if !msg.body.isEmpty {
                        Text(msg.body)
                            .font(SpikeFont.regular(15.5))
                            .foregroundStyle(msg.out ? SpikeColor.onBubbleOut : SpikeColor.text)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(msg.out ? SpikeColor.bubbleOut : SpikeColor.subtle)
                )
                .contextMenu {
                    if !msg.deleted {
                        Button("Reply", systemImage: "arrowshape.turn.up.left") {
                            editingMessage = nil
                            replyingTo = msg
                        }
                        Menu("React", systemImage: "face.smiling") {
                            ForEach(["👍", "❤️", "😂", "🔥", "👀"], id: \.self) { emoji in
                                Button(emoji) {
                                    model.run { try await model.react(messageId: msg.id, emoji: emoji) }
                                }
                            }
                        }
                        if !msg.body.isEmpty {
                            Button("Copy", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = msg.body
                            }
                        }
                        if msg.out && msg.fileName == nil {
                            Button("Edit", systemImage: "pencil") {
                                replyingTo = nil
                                editingMessage = msg
                                draft = msg.body
                            }
                        }
                        if msg.out {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                model.run { try await model.deleteMessage(id: msg.id) }
                            }
                        }
                    }
                }

                if !msg.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(msg.reactions) { r in
                            Button {
                                model.run { try await model.react(messageId: msg.id, emoji: r.emoji) }
                            } label: {
                                Text("\(r.emoji) \(r.count)")
                                    .font(SpikeFont.medium(12))
                                    .foregroundStyle(SpikeColor.text)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill(SpikeColor.subtle)
                                            .overlay(
                                                Capsule().stroke(r.mine ? SpikeColor.accent : SpikeColor.border, lineWidth: 1)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 5) {
                    Text(TimeFormat.clock(msg.ts))
                    if msg.edited && !msg.deleted { Text("· edited") }
                    if msg.out && msg.waiting { Text("· waiting") }
                    if msg.out && msg.notSent {
                        Text("· not sent")
                            .foregroundStyle(SpikeColor.danger)
                    }
                }
                .font(SpikeFont.regular(11))
                .foregroundStyle(SpikeColor.muted)
                .padding(.horizontal, 4)
            }

            if !msg.out { Spacer(minLength: 48) }
        }
    }

    private var composerBar: some View {
        VStack(spacing: 0) {
            Divider().overlay(SpikeColor.border)

            if let edit = editingMessage {
                bannerStrip(title: "Editing message", preview: edit.body) {
                    editingMessage = nil
                    draft = ""
                }
            } else if let reply = replyingTo {
                bannerStrip(title: "Replying to \(reply.out ? "yourself" : (reply.from ?? title))", preview: reply.body) {
                    replyingTo = nil
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Choose file", systemImage: "doc") {
                        showFileImporter = true
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(SpikeColor.avatarText)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(SpikeColor.subtle))
                }

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(SpikeColor.avatarText)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(SpikeColor.subtle))
                }

                HStack(alignment: .bottom, spacing: 6) {
                    TextField("Message", text: $draft, axis: .vertical)
                        .font(SpikeFont.regular(15.5))
                        .lineLimit(1...5)
                        .padding(.vertical, 8)
                        .padding(.leading, 12)

                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(SpikeColor.teal)
                        .padding(.trailing, 10)
                        .padding(.bottom, 10)
                }
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(SpikeColor.subtle)
                )

                let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.busy
                Button(action: sendCurrentDraft) {
                    Image(systemName: editingMessage != nil ? "checkmark" : "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SpikeColor.onAccent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(SpikeColor.accent.opacity(canSend ? 1 : 0.35)))
                }
                .disabled(!canSend)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(SpikeColor.surface)
        }
    }

    private func bannerStrip(title: String, preview: String, onCancel: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SpikeFont.semibold(12))
                    .foregroundStyle(SpikeColor.teal)
                Text(preview)
                    .font(SpikeFont.regular(12.5))
                    .foregroundStyle(SpikeColor.muted)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(SpikeColor.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(SpikeColor.subtle)
    }

    private func sendCurrentDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let edit = editingMessage {
            editingMessage = nil
            draft = ""
            model.run { try await model.editMessage(id: edit.id, text: text) }
        } else {
            let replyId = replyingTo?.id
            replyingTo = nil
            draft = ""
            model.run { try await model.sendMessage(text: text, replyTo: replyId) }
        }
    }

    private func handleImportedFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            model.run {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try await model.sendFile(fileURL: tmp, fileName: url.lastPathComponent)
            }
        case .failure(let err):
            model.showNotice(err.localizedDescription)
        }
    }

    private func handleSelectedPhoto(_ item: PhotosPickerItem) {
        model.run {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let fileName = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try data.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await model.sendFile(fileURL: tmp, fileName: fileName)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
