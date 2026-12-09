import SwiftUI

private enum ChatRowItem: Identifiable {
    case contact(Contact)
    case group(GroupSummary)

    var id: String {
        switch self {
        case .contact(let c): return "dm:\(c.name)"
        case .group(let g): return "grp:\(g.id)"
        }
    }

    var sortTs: Int64 {
        switch self {
        case .contact(let c): return c.lastTs
        case .group(let g): return g.lastTs
        }
    }

    var displayName: String {
        switch self {
        case .contact(let c): return c.name
        case .group(let g): return g.name
        }
    }

    var target: ChatTarget {
        switch self {
        case .contact(let c): return .direct(c.name)
        case .group(let g): return .group(g.id)
        }
    }
}

struct ChatsView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject var model: AppModel

    @State private var searchText = ""
    @State private var showAddContact = false
    @State private var showNewGroup = false
    @State private var showRequests = false
    @State private var navPath: [ChatTarget] = []
    @State private var splitSelection: ChatTarget?

    private var rows: [ChatRowItem] {
        guard let ov = model.overview else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var items: [ChatRowItem] = []
        items.append(contentsOf: ov.contacts.map { .contact($0) })
        items.append(contentsOf: ov.groups.map { .group($0) })
        if !query.isEmpty {
            items = items.filter { $0.displayName.lowercased().contains(query) }
        }
        return items.sorted { a, b in
            if a.sortTs != b.sortTs { return a.sortTs > b.sortTs }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    private func waitingApproval(for contact: Contact) -> AgentAsk? {
        model.agents?.requests.first(where: { $0.from == contact.name && $0.status == "waiting" })
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                // iPad / iPhone Pro Max landscape two-pane layout (docs/ios-plan.md §2)
                NavigationSplitView {
                    chatListContent(isSplit: true)
                } detail: {
                    if let selected = splitSelection ?? model.activeChat {
                        ConversationView(model: model, target: selected)
                    } else {
                        VStack(spacing: 14) {
                            SpikeMarkView(size: 56)
                            Text("Select a conversation")
                                .font(SpikeFont.medium(16))
                                .foregroundStyle(SpikeColor.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SpikeColor.bg)
                    }
                }
            } else {
                NavigationStack(path: $navPath) {
                    chatListContent(isSplit: false)
                        .navigationDestination(for: ChatTarget.self) { target in
                            ConversationView(model: model, target: target)
                        }
                }
                .onChange(of: navPath) { _, path in
                    if path.isEmpty {
                        model.openChat(nil)
                    }
                }
            }
        }
        .sheet(isPresented: $showAddContact) {
            AddContactSheet(model: model)
        }
        .sheet(isPresented: $showNewGroup) {
            NewGroupSheet(model: model)
        }
        .sheet(isPresented: $showRequests) {
            MessageRequestsSheet(model: model)
        }
    }

    @ViewBuilder
    private func chatListContent(isSplit: Bool) -> some View {
        List {
            // Status & Message Requests bar
            Section {
                HStack(spacing: 8) {
                    relayStatusChip
                    if let reqs = model.overview?.requests, reqs > 0 {
                        Button {
                            showRequests = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "tray.full.fill")
                                    .font(.system(size: 12))
                                Text("\(reqs) request\(reqs == 1 ? "" : "s")")
                                    .font(SpikeFont.medium(12.5))
                            }
                            .foregroundStyle(SpikeColor.amberText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(SpikeColor.amberBg))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(SpikeColor.bg)
            }

            if rows.isEmpty {
                Section {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 36, weight: .regular))
                            .foregroundStyle(SpikeColor.muted)
                            .frame(width: 64, height: 64)
                            .background(RoundedRectangle(cornerRadius: 20).fill(SpikeColor.subtle))

                        Text(searchText.isEmpty ? "No conversations yet.\nAdd a contact or share an invite link to start an encrypted chat." : "No matching chats.")
                            .font(SpikeFont.regular(14.5))
                            .foregroundStyle(SpikeColor.muted)
                            .multilineTextAlignment(.center)

                        if searchText.isEmpty {
                            SpikePrimaryButton(title: "Add a contact", icon: "person.badge.plus") {
                                showAddContact = true
                            }
                            .frame(maxWidth: 240)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                    .listRowSeparator(.hidden)
                    .listRowBackground(SpikeColor.bg)
                }
            } else {
                Section {
                    ForEach(rows) { item in
                        if isSplit {
                            Button {
                                splitSelection = item.target
                            } label: {
                                rowView(item)
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(splitSelection == item.target ? SpikeColor.subtle : SpikeColor.bg)
                        } else {
                            NavigationLink(value: item.target) {
                                rowView(item)
                            }
                            .listRowBackground(SpikeColor.bg)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(SpikeColor.bg)
        .navigationTitle("Chats")
        .searchable(text: $searchText, prompt: "Search contacts and groups")
        .refreshable {
            await model.syncNow()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showNewGroup = true
                } label: {
                    Image(systemName: "person.3")
                }
                .accessibilityLabel("New group")

                Button {
                    showAddContact = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("Add contact")
            }
        }
    }

    private var relayStatusChip: some View {
        Button {
            Task { await model.syncNow() }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(relayDotColor)
                    .frame(width: 8, height: 8)
                Text(relayLabel)
                    .font(SpikeFont.medium(12.5))
                    .foregroundStyle(SpikeColor.avatarText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(SpikeColor.subtle))
        }
        .buttonStyle(.plain)
    }

    private var relayDotColor: Color {
        switch model.relayOk {
        case true: return SpikeColor.teal
        case false: return SpikeColor.danger
        case nil: return SpikeColor.muted
        }
    }

    private var relayLabel: String {
        switch model.relayOk {
        case true: return "Connected"
        case false: return "Relay offline · Tap to retry"
        case nil: return "Connecting…"
        }
    }

    @ViewBuilder
    private func rowView(_ item: ChatRowItem) -> some View {
        switch item {
        case .contact(let c):
            let pendingAsk = waitingApproval(for: c)
            HStack(spacing: 12) {
                AvatarView(text: c.name, size: 46, isAgent: c.agent)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(c.name)
                            .font(c.unread > 0 ? SpikeFont.semibold(15.5) : SpikeFont.medium(15.5))
                            .foregroundStyle(SpikeColor.text)
                            .lineLimit(1)
                        if c.verified {
                            VerifiedBadge(size: 13)
                        }
                        Spacer()
                        Text(TimeFormat.listTime(c.lastTs))
                            .font(SpikeFont.regular(12))
                            .foregroundStyle(SpikeColor.muted)
                    }

                    HStack(spacing: 6) {
                        if let ask = pendingAsk {
                            let label: String = {
                                if let cents = ask.amountCents {
                                    return "Needs your approval · \(TimeFormat.formatAmount(cents: cents, currency: ask.typed["currency"]))"
                                }
                                return "Needs your approval"
                            }()
                            Text(label)
                                .font(SpikeFont.medium(13.5))
                                .foregroundStyle(SpikeColor.amberText)
                                .lineLimit(1)
                        } else if c.keyChanged > 0 {
                            Text("Safety number changed")
                                .font(SpikeFont.medium(13.5))
                                .foregroundStyle(SpikeColor.danger)
                                .lineLimit(1)
                        } else if let last = c.last, !last.isEmpty {
                            Text(last)
                                .font(SpikeFont.regular(13.5))
                                .foregroundStyle(SpikeColor.muted)
                                .lineLimit(1)
                        } else if !c.verified {
                            Text("Not verified")
                                .font(SpikeFont.regular(13.5))
                                .foregroundStyle(SpikeColor.danger)
                                .lineLimit(1)
                        } else {
                            Text("Encrypted chat")
                                .font(SpikeFont.regular(13.5))
                                .foregroundStyle(SpikeColor.muted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if c.unsent > 0 {
                            Image(systemName: "clock")
                                .font(.system(size: 11))
                                .foregroundStyle(SpikeColor.muted)
                        }
                        if c.unread > 0 {
                            Text("\(c.unread)")
                                .font(SpikeFont.semibold(11.5))
                                .foregroundStyle(SpikeColor.onAccent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(SpikeColor.accent))
                        }
                    }
                }
            }
            .padding(.vertical, 4)

        case .group(let g):
            HStack(spacing: 12) {
                AvatarView(text: g.name, size: 46, square: true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(g.name)
                            .font(g.unread > 0 ? SpikeFont.semibold(15.5) : SpikeFont.medium(15.5))
                            .foregroundStyle(SpikeColor.text)
                            .lineLimit(1)
                        if g.large {
                            SpikeTag(text: "MLS", kind: .neutral)
                        }
                        Spacer()
                        Text(TimeFormat.listTime(g.lastTs))
                            .font(SpikeFont.regular(12))
                            .foregroundStyle(SpikeColor.muted)
                    }

                    HStack(spacing: 6) {
                        if g.status == "invited" {
                            Text("Invited by \(g.invitedBy ?? "someone")")
                                .font(SpikeFont.medium(13.5))
                                .foregroundStyle(SpikeColor.amberText)
                                .lineLimit(1)
                        } else if let last = g.last, !last.isEmpty {
                            Text(last)
                                .font(SpikeFont.regular(13.5))
                                .foregroundStyle(SpikeColor.muted)
                                .lineLimit(1)
                        } else {
                            Text("\(g.members) members")
                                .font(SpikeFont.regular(13.5))
                                .foregroundStyle(SpikeColor.muted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if g.unread > 0 {
                            Text("\(g.unread)")
                                .font(SpikeFont.semibold(11.5))
                                .foregroundStyle(SpikeColor.onAccent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(SpikeColor.accent))
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}
