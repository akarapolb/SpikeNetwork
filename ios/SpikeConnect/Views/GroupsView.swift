import SwiftUI

struct NewGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var name = ""
    @State private var selectedMembers: Set<String> = []
    @State private var isLargeMLS = false
    @State private var anyCanAdd = false
    @State private var historyWeek = true

    private var people: [Contact] {
        (model.overview?.contacts ?? []).filter { !$0.agent }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Group name") {
                    TextField("e.g. Design Team", text: $name)
                }

                Section {
                    Toggle("Large group (MLS, up to 500)", isOn: $isLargeMLS)
                        .tint(SpikeColor.teal)
                    if !isLargeMLS {
                        Toggle("Anyone can add members", isOn: $anyCanAdd)
                            .tint(SpikeColor.teal)
                        Toggle("Share last 7 days with new members", isOn: $historyWeek)
                            .tint(SpikeColor.teal)
                    }
                } header: {
                    Text("Options")
                } footer: {
                    if isLargeMLS {
                        Text("Large groups use MLS (Message Layer Security) with cryptographic re-keying on member removal.")
                    } else {
                        Text("Small groups support up to 20 members.")
                    }
                }

                Section("Members (\(selectedMembers.count))") {
                    if people.isEmpty {
                        Text("Add contacts first to create a group.")
                            .foregroundStyle(SpikeColor.muted)
                    } else {
                        ForEach(people) { person in
                            Button {
                                if selectedMembers.contains(person.name) {
                                    selectedMembers.remove(person.name)
                                } else {
                                    selectedMembers.insert(person.name)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(text: person.name, size: 36)
                                    Text(person.name)
                                        .foregroundStyle(SpikeColor.text)
                                    if person.verified {
                                        VerifiedBadge(size: 13)
                                    }
                                    Spacer()
                                    Image(systemName: selectedMembers.contains(person.name) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedMembers.contains(person.name) ? SpikeColor.teal : SpikeColor.muted)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("New group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let groupName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let members = Array(selectedMembers)
                        let large = isLargeMLS
                        model.run {
                            if large {
                                _ = try await Bridge.shared.call("group_create_large", args: [
                                    "name": groupName,
                                    "members": members,
                                ])
                                await model.refresh()
                            } else {
                                try await model.createGroup(
                                    name: groupName,
                                    members: members,
                                    anyCanAdd: anyCanAdd,
                                    historyWeek: historyWeek
                                )
                            }
                            model.showNotice(large ? "Large MLS group created." : "Group created.")
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedMembers.isEmpty || model.busy)
                }
            }
        }
    }
}

struct GroupInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let groupId: String

    @State private var showRenameAlert = false
    @State private var newName = ""
    @State private var showAddMembers = false
    @State private var addContactMember: GroupMember?
    @State private var addContactName = ""

    var body: some View {
        NavigationStack {
            List {
                if let g = model.groupDetail {
                    Section {
                        HStack(spacing: 14) {
                            AvatarView(text: g.name, size: 52, square: true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(g.name)
                                    .font(SpikeFont.semibold(19))
                                Text("\(g.members.count) of \(g.max) members\(g.large ? " · MLS" : "")")
                                    .font(SpikeFont.regular(13.5))
                                    .foregroundStyle(SpikeColor.muted)
                            }
                        }
                        .padding(.vertical, 6)

                        if g.meAdmin && !g.large {
                            Button {
                                newName = g.name
                                showRenameAlert = true
                            } label: {
                                Label("Rename group", systemImage: "pencil")
                            }

                            Toggle("Anyone can add members", isOn: Binding(
                                get: { g.addBy == "any" },
                                set: { any in
                                    model.run {
                                        _ = try await Bridge.shared.call("group_set_add_by", args: [
                                            "id": groupId,
                                            "any": any,
                                        ])
                                        await model.refresh()
                                    }
                                }
                            ))
                            .tint(SpikeColor.teal)
                        }

                        if g.canAdd {
                            Button {
                                showAddMembers = true
                            } label: {
                                Label("Add members", systemImage: "person.badge.plus")
                            }
                        }
                    }

                    Section("Members") {
                        ForEach(g.members) { member in
                            HStack(spacing: 10) {
                                AvatarView(text: member.name, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(member.you ? "\(member.name) (You)" : member.name)
                                            .font(SpikeFont.medium(15))
                                        if member.verified {
                                            VerifiedBadge(size: 13)
                                        }
                                    }
                                    if !member.contact && !member.you {
                                        Text("Not in your contacts")
                                            .font(SpikeFont.regular(12))
                                            .foregroundStyle(SpikeColor.muted)
                                    }
                                }
                                Spacer()
                                if member.admin {
                                    SpikeTag(text: "Admin", kind: .neutral)
                                }
                            }
                            .contextMenu {
                                if !member.contact && !member.you {
                                    Button("Add as contact", systemImage: "person.badge.plus") {
                                        addContactName = member.name
                                        addContactMember = member
                                    }
                                }
                                if g.meAdmin && !member.you && !member.admin && !g.large {
                                    Button("Make admin", systemImage: "star") {
                                        model.run {
                                            _ = try await Bridge.shared.call("group_make_admin", args: [
                                                "id": groupId,
                                                "owner": member.owner,
                                            ])
                                            await model.refresh()
                                            model.showNotice("\(member.name) is now an admin.")
                                        }
                                    }
                                }
                                if g.meAdmin && !member.you {
                                    Button("Remove from group", systemImage: "person.fill.xmark", role: .destructive) {
                                        model.run {
                                            _ = try await Bridge.shared.call("group_remove", args: [
                                                "id": groupId,
                                                "owner": member.owner,
                                            ])
                                            await model.refresh()
                                            model.showNotice("Removed \(member.name).")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Section {
                        Button("Leave group", role: .destructive) {
                            model.run {
                                try await model.leaveGroup(id: groupId)
                                dismiss()
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Group info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Rename group", isPresented: $showRenameAlert) {
                TextField("Group name", text: $newName)
                Button("Save") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    model.run {
                        _ = try await Bridge.shared.call("group_rename", args: [
                            "id": groupId,
                            "name": trimmed,
                        ])
                        await model.refresh()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Add as contact", isPresented: Binding(
                get: { addContactMember != nil },
                set: { if !$0 { addContactMember = nil } }
            )) {
                TextField("Contact name", text: $addContactName)
                Button("Add") {
                    guard let m = addContactMember else { return }
                    let finalName = addContactName.trimmingCharacters(in: .whitespacesAndNewlines)
                    addContactMember = nil
                    guard !finalName.isEmpty else { return }
                    model.run {
                        _ = try await Bridge.shared.call("add_member_as_contact", args: [
                            "owner": m.owner,
                            "name": finalName,
                        ])
                        await model.refresh()
                        model.showNotice("Added \(finalName) to contacts.")
                    }
                }
                Button("Cancel", role: .cancel) { addContactMember = nil }
            }
            .sheet(isPresented: $showAddMembers) {
                AddGroupMembersSheet(model: model, groupId: groupId)
            }
        }
    }
}

private struct AddGroupMembersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let groupId: String

    @State private var selected: Set<String> = []

    private var eligibleContacts: [Contact] {
        let existingNames = Set((model.groupDetail?.members ?? []).map { $0.name })
        return (model.overview?.contacts ?? []).filter { !$0.agent && !existingNames.contains($0.name) }
    }

    var body: some View {
        NavigationStack {
            List {
                if eligibleContacts.isEmpty {
                    Text("All your contacts are already in this group.")
                        .foregroundStyle(SpikeColor.muted)
                } else {
                    ForEach(eligibleContacts) { c in
                        Button {
                            if selected.contains(c.name) { selected.remove(c.name) }
                            else { selected.insert(c.name) }
                        } label: {
                            HStack(spacing: 12) {
                                AvatarView(text: c.name, size: 36)
                                Text(c.name)
                                    .foregroundStyle(SpikeColor.text)
                                Spacer()
                                Image(systemName: selected.contains(c.name) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(c.name) ? SpikeColor.teal : SpikeColor.muted)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Add members")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let names = Array(selected)
                        model.run {
                            _ = try await Bridge.shared.call("group_add", args: [
                                "id": groupId,
                                "names": names,
                            ])
                            await model.refresh()
                            model.showNotice("Invited \(names.count) member(s).")
                            dismiss()
                        }
                    }
                    .disabled(selected.isEmpty || model.busy)
                }
            }
        }
    }
}
