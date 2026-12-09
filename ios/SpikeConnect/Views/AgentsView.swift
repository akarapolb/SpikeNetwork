import SwiftUI

struct AgentsView: View {
    @ObservedObject var model: AppModel
    @State private var showNewGrant = false

    private var waitingRequests: [AgentAsk] {
        (model.agents?.requests ?? []).filter { $0.status == "waiting" }
    }

    private var decidedRequests: [AgentAsk] {
        Array((model.agents?.requests ?? []).filter { $0.status != "waiting" }.prefix(15))
    }

    var body: some View {
        NavigationStack {
            List {
                if let agents = model.agents {
                    if agents.requests.isEmpty && agents.grants.isEmpty {
                        Section {
                            VStack(spacing: 14) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 32))
                                    .foregroundStyle(SpikeColor.muted)
                                    .frame(width: 64, height: 64)
                                    .background(RoundedRectangle(cornerRadius: 20).fill(SpikeColor.subtle))
                                Text("No agents yet.\nStanding permissions and approval requests from AI agents will appear here.")
                                    .font(SpikeFont.regular(14.5))
                                    .foregroundStyle(SpikeColor.muted)
                                    .multilineTextAlignment(.center)
                                if agents.approver {
                                    SpikePrimaryButton(title: "Give an agent a grant", icon: "plus") {
                                        showNewGrant = true
                                    }
                                    .frame(maxWidth: 260)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 44)
                            .listRowSeparator(.hidden)
                            .listRowBackground(SpikeColor.bg)
                        }
                    } else {
                        Section("Waiting for you") {
                            if waitingRequests.isEmpty {
                                Text("Nothing waiting")
                                    .foregroundStyle(SpikeColor.muted)
                            } else {
                                ForEach(waitingRequests) { req in
                                    NavigationLink {
                                        AgentRequestDetailView(model: model, requestId: req.id)
                                    } label: {
                                        agentAskRow(req, isWaiting: true)
                                    }
                                }
                            }
                        }

                        Section("Allowed agents") {
                            if agents.grants.isEmpty {
                                Text("No standing grants")
                                    .foregroundStyle(SpikeColor.muted)
                            } else {
                                ForEach(agents.grants) { grant in
                                    HStack(spacing: 12) {
                                        AvatarView(text: grant.agent, size: 42, isAgent: true)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(grant.agent)
                                                .font(SpikeFont.medium(15))
                                            Text(grantSubtitle(grant))
                                                .font(SpikeFont.regular(13))
                                                .foregroundStyle(SpikeColor.muted)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if agents.approver {
                                            Button("Revoke", role: .destructive) {
                                                model.run {
                                                    try await model.revokeAgent(name: grant.agent)
                                                    model.showNotice("Revoked \(grant.agent).")
                                                }
                                            }
                                            .font(SpikeFont.medium(13))
                                        }
                                    }
                                }
                            }
                        }

                        if !decidedRequests.isEmpty {
                            Section("Decided") {
                                ForEach(decidedRequests) { req in
                                    NavigationLink {
                                        AgentRequestDetailView(model: model, requestId: req.id)
                                    } label: {
                                        agentAskRow(req, isWaiting: false)
                                    }
                                }
                            }
                        }

                        if agents.logOk != nil {
                            Section {
                                NavigationLink {
                                    AgentLogView(entries: agents.log, intact: agents.logOk == true)
                                } label: {
                                    HStack {
                                        Label("Activity log", systemImage: "list.bullet.rectangle")
                                        Spacer()
                                        SpikeTag(
                                            text: agents.logOk == true ? "Chain OK" : "Check failed",
                                            kind: agents.logOk == true ? .teal : .red
                                        )
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Agents")
            .toolbar {
                if model.agents?.approver == true {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showNewGrant = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Give an agent a grant")
                    }
                }
            }
            .sheet(isPresented: $showNewGrant) {
                NewGrantSheet(model: model)
            }
            .refreshable {
                await model.syncNow()
            }
        }
    }

    private func grantSubtitle(_ g: AgentGrant) -> String {
        if let max = g.maxCents {
            return "Up to \(TimeFormat.formatAmount(cents: max)) · \(g.perHour)/hr"
        }
        return "\(g.scopes.joined(separator: ", ")) · no payments"
    }

    private func agentAskRow(_ r: AgentAsk, isWaiting: Bool) -> some View {
        HStack(spacing: 12) {
            AvatarView(text: r.from, size: 42, isAgent: true)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(r.from)
                        .font(isWaiting ? SpikeFont.semibold(15) : SpikeFont.medium(15))
                    Spacer()
                    Text(TimeFormat.listTime(r.received))
                        .font(SpikeFont.regular(12))
                        .foregroundStyle(SpikeColor.muted)
                }
                Text(r.summary ?? "“\(r.note)”")
                    .font(isWaiting ? SpikeFont.medium(13.5) : SpikeFont.regular(13.5))
                    .foregroundStyle(isWaiting ? SpikeColor.amberText : SpikeColor.muted)
                    .lineLimit(1)
            }
        }
    }
}

struct AgentRequestDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let requestId: String

    private var request: AgentAsk? {
        model.agents?.requests.first(where: { $0.id == requestId })
    }

    var body: some View {
        ScrollView {
            if let r = request {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        AvatarView(text: r.from, size: 48, isAgent: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.from)
                                .font(SpikeFont.semibold(18))
                            SpikeTag(
                                text: r.status.capitalized,
                                kind: r.status == "waiting" ? .amber : (r.status == "approved" ? .teal : .red)
                            )
                        }
                    }

                    // Signed action card
                    VStack(alignment: .leading, spacing: 12) {
                        Text(r.summary ?? r.scope)
                            .font(SpikeFont.semibold(22))
                            .foregroundStyle(SpikeColor.text)

                        if !r.typed.isEmpty {
                            Divider()
                            ForEach(r.typed.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text(key)
                                        .font(SpikeFont.regular(13.5))
                                        .foregroundStyle(SpikeColor.muted)
                                    Spacer()
                                    Text(r.typed[key] ?? "")
                                        .font(SpikeFont.monoMedium(13.5))
                                        .foregroundStyle(SpikeColor.text)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(SpikeColor.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(r.status == "waiting" ? SpikeColor.amberBorder : SpikeColor.borderStrong, lineWidth: 1)
                            )
                    )

                    if !r.note.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("AGENT'S NOTE (UNVERIFIED)")
                                .font(SpikeFont.monoMedium(11))
                                .foregroundStyle(SpikeColor.muted)
                            Text("“\(r.note)”")
                                .font(SpikeFont.regular(14.5))
                                .foregroundStyle(SpikeColor.text)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 12).fill(SpikeColor.subtle))
                        }
                    }

                    if r.status == "waiting" {
                        VStack(spacing: 10) {
                            let approveLabel: String = {
                                if let cents = r.amountCents {
                                    return "Approve \(TimeFormat.formatAmount(cents: cents, currency: r.typed["currency"]))"
                                }
                                return "Approve"
                            }()
                            SpikePrimaryButton(title: approveLabel, icon: "checkmark", disabled: model.busy) {
                                model.run {
                                    try await model.decideAgent(id: r.id, approve: true)
                                    dismiss()
                                }
                            }
                            SpikeOutlineButton(title: "Deny", danger: true, disabled: model.busy) {
                                model.run {
                                    try await model.decideAgent(id: r.id, approve: false)
                                    dismiss()
                                }
                            }
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(20)
            } else {
                Text("This request is no longer available.")
                    .foregroundStyle(SpikeColor.muted)
                    .padding(24)
            }
        }
        .background(SpikeColor.bg)
        .navigationTitle("Agent request")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AgentLogView: View {
    let entries: [AgentLogEntry]
    let intact: Bool

    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: intact ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(intact ? SpikeColor.teal : SpikeColor.danger)
                    Text(intact ? "Hash-chained audit log verified." : "Audit log integrity check failed.")
                        .font(SpikeFont.medium(14))
                }
            }

            Section("Entries (\(entries.count))") {
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("#\(entry.seq) · \(entry.event)")
                                .font(SpikeFont.semibold(14))
                            Spacer()
                            Text(TimeFormat.listTime(entry.ts))
                                .font(SpikeFont.regular(12))
                                .foregroundStyle(SpikeColor.muted)
                        }
                        Text("\(entry.agent) — \(entry.detail)")
                            .font(SpikeFont.regular(13.5))
                            .foregroundStyle(SpikeColor.text)
                        Text(entry.hash.prefix(24) + "…")
                            .font(SpikeFont.mono(11))
                            .foregroundStyle(SpikeColor.muted)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .navigationTitle("Activity log")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ActionTypeDTO: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let fields: [String]
    let money: Bool
    let template: String
}

/// Create or update a standing permission grant for an agent (ADR 0014 / 0017).
struct NewGrantSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel

    @State private var selectedAgent = ""
    @State private var actionTypes: [ActionTypeDTO] = []
    @State private var selectedScopes: Set<String> = []
    @State private var days = 30
    @State private var perHour = 10
    @State private var maxAmountText = ""
    @State private var autoBelowText = ""
    @State private var dailyCapText = ""
    @State private var typedOnly = true

    private var contacts: [Contact] {
        model.overview?.contacts ?? []
    }

    private func parseCents(_ text: String) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let d = Double(cleaned), d >= 0 else { return nil }
        return Int((d * 100).rounded())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Agent contact") {
                    if contacts.isEmpty {
                        Text("Add an agent as a contact first.")
                            .foregroundStyle(SpikeColor.muted)
                    } else {
                        Picker("Contact", selection: $selectedAgent) {
                            Text("Choose…").tag("")
                            ForEach(contacts) { c in
                                Text(c.name).tag(c.name)
                            }
                        }
                    }
                }

                Section("Allowed action types") {
                    ForEach(actionTypes) { t in
                        Button {
                            if selectedScopes.contains(t.name) { selectedScopes.remove(t.name) }
                            else { selectedScopes.insert(t.name) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name)
                                        .font(SpikeFont.monoMedium(14))
                                        .foregroundStyle(SpikeColor.text)
                                    Text(t.template)
                                        .font(SpikeFont.regular(12))
                                        .foregroundStyle(SpikeColor.muted)
                                }
                                Spacer()
                                Image(systemName: selectedScopes.contains(t.name) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedScopes.contains(t.name) ? SpikeColor.teal : SpikeColor.muted)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("Limits") {
                    Stepper("Valid for \(days) days", value: $days, in: 1...365)
                    Stepper("Up to \(perHour) requests / hour", value: $perHour, in: 1...120)
                    Toggle("Typed actions only (recommended)", isOn: $typedOnly)
                        .tint(SpikeColor.teal)
                }

                Section {
                    TextField("Max per request (e.g. 50.00)", text: $maxAmountText)
                        .keyboardType(.decimalPad)
                    TextField("Auto-approve below (optional)", text: $autoBelowText)
                        .keyboardType(.decimalPad)
                    TextField("Daily spending cap (optional)", text: $dailyCapText)
                        .keyboardType(.decimalPad)
                } header: {
                    Text("Spending limits (optional)")
                } footer: {
                    Text("Leave blank if this agent should not request payments.")
                }
            }
            .navigationTitle("Grant agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var req: [String: Any] = [
                            "agent": selectedAgent,
                            "scopes": Array(selectedScopes),
                            "days": days,
                            "per_hour": perHour,
                            "typed_only": typedOnly,
                        ]
                        if let m = parseCents(maxAmountText) { req["max_cents"] = m }
                        if let a = parseCents(autoBelowText) { req["auto_below_cents"] = a }
                        if let d = parseCents(dailyCapText) { req["daily_cents"] = d }
                        model.run {
                            _ = try await Bridge.shared.call("grant", args: ["request": req])
                            await model.refresh()
                            model.showNotice("Grant saved for \(selectedAgent).")
                            dismiss()
                        }
                    }
                    .disabled(selectedAgent.isEmpty || selectedScopes.isEmpty || model.busy)
                }
            }
            .task {
                if let list = try? await Bridge.shared.decode([ActionTypeDTO].self, command: "action_types") {
                    actionTypes = list
                }
                if selectedAgent.isEmpty, let first = contacts.first {
                    selectedAgent = first.name
                }
            }
        }
    }
}
