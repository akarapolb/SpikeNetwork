import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Encrypted notes & files synced strictly between your own linked devices (`own_notes` / `send_to_devices`).
struct OwnNotesView: View {
    @ObservedObject var model: AppModel

    @State private var notes: [Message] = []
    @State private var draft = ""
    @State private var showFileImporter = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var shareFileURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if notes.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "note.text")
                                    .font(.system(size: 32))
                                    .foregroundStyle(SpikeColor.muted)
                                Text("Notes and files sent here stay encrypted between your own linked devices.")
                                    .font(SpikeFont.regular(14))
                                    .foregroundStyle(SpikeColor.muted)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.vertical, 48)
                            .padding(.horizontal, 24)
                        } else {
                            ForEach(notes) { msg in
                                HStack {
                                    Spacer(minLength: 40)
                                    VStack(alignment: .trailing, spacing: 4) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            if let fileName = msg.fileName, !msg.deleted {
                                                Button {
                                                    model.run {
                                                        shareFileURL = try await model.saveAttachment(messageId: msg.id)
                                                    }
                                                } label: {
                                                    HStack(spacing: 8) {
                                                        Image(systemName: "doc.fill")
                                                        VStack(alignment: .leading, spacing: 1) {
                                                            Text(fileName)
                                                                .font(SpikeFont.medium(13.5))
                                                                .lineLimit(1)
                                                            Text(TimeFormat.formatBytes(msg.fileSize))
                                                                .font(SpikeFont.regular(11.5))
                                                                .opacity(0.75)
                                                        }
                                                        Image(systemName: "arrow.down.circle")
                                                    }
                                                    .foregroundStyle(SpikeColor.onBubbleOut)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                            if !msg.body.isEmpty {
                                                Text(msg.body)
                                                    .font(SpikeFont.regular(15))
                                                    .foregroundStyle(SpikeColor.onBubbleOut)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .fill(SpikeColor.bubbleOut)
                                        )
                                        Text(TimeFormat.clock(msg.ts))
                                            .font(SpikeFont.regular(11))
                                            .foregroundStyle(SpikeColor.muted)
                                    }
                                }
                                .id(msg.id)
                            }
                        }
                    }
                    .padding(14)
                }
                .onChange(of: notes.last?.id) { _, lastId in
                    if let lastId {
                        withAnimation { proxy.scrollTo(lastId, anchor: .bottom) }
                    }
                }
            }

            Divider().overlay(SpikeColor.border)

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(SpikeColor.avatarText)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(SpikeColor.subtle))
                }

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Image(systemName: "photo")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(SpikeColor.avatarText)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(SpikeColor.subtle))
                }

                TextField("Note to your devices", text: $draft, axis: .vertical)
                    .font(SpikeFont.regular(15))
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 18).fill(SpikeColor.subtle))

                let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.busy
                Button {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft = ""
                    model.run {
                        _ = try await Bridge.shared.call("send_to_devices", args: ["text": text])
                        await loadNotes()
                    }
                } label: {
                    Image(systemName: "arrow.up")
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
        .background(SpikeColor.bg)
        .navigationTitle("My devices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadNotes() }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL { ShareSheet(items: [url]) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                model.run {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    _ = try await Bridge.shared.call("send_to_devices", args: [
                        "text": "",
                        "path": tmp.path,
                        "file_name": url.lastPathComponent,
                    ])
                    await loadNotes()
                }
            }
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            selectedPhoto = nil
            model.run {
                guard let data = try await item.loadTransferable(type: Data.self) else { return }
                let name = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try data.write(to: tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                _ = try await Bridge.shared.call("send_to_devices", args: [
                    "text": "",
                    "path": tmp.path,
                    "file_name": name,
                ])
                await loadNotes()
            }
        }
    }

    private func loadNotes() async {
        if let arr = try? await Bridge.shared.arr("own_notes") {
            notes = ModelParser.parseMessages(arr)
        }
    }
}
