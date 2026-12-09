import Foundation

// MARK: - App Status

struct AppStatusDTO: Decodable, Sendable {
    let exists: Bool
    let unlocked: Bool
}

// MARK: - Overview & Identity

struct DeviceInfo: Identifiable, Hashable, Sendable {
    let id: String
    let isThis: Bool
    let approver: Bool
}

struct MeInfo: Sendable {
    let fingerprint: String
    let card: String
    let devices: Int
    let deviceList: [DeviceInfo]
    let listVersion: Int64
    let approver: Bool
    let name: String
}

struct ContactDevice: Identifiable, Hashable, Sendable {
    let id: String
    let lastHeard: Int64
}

struct Contact: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let verified: Bool
    let fingerprint: String
    let devices: Int
    let unread: Int
    let last: String?
    let lastTs: Int64
    let agent: Bool
    let deviceList: [ContactDevice]
    let keyChanged: Int64
    let verifiedAt: Int64
    let unsent: Int
}

struct GroupSummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let members: Int
    let unread: Int
    let status: String
    let invitedBy: String?
    let unverified: Int
    let large: Bool
    let last: String?
    let lastTs: Int64
}

struct Overview: Sendable {
    let me: MeInfo
    let contacts: [Contact]
    let groups: [GroupSummary]
    let requests: Int
    let relay: String
}

// MARK: - Messages

struct MessageQuote: Hashable, Sendable {
    let id: String
    let out: Bool
    let from: String?
    let text: String
    let deleted: Bool
}

struct MessageReaction: Identifiable, Hashable, Sendable {
    var id: String { emoji }
    let emoji: String
    let count: Int
    let mine: Bool
}

struct Message: Identifiable, Hashable, Sendable {
    let id: String
    let out: Bool
    let ts: Int64
    let body: String
    let edited: Bool
    let deleted: Bool
    let from: String?
    let fromVerified: Bool
    let fileName: String?
    let fileSize: Int64
    let reply: MessageQuote?
    let reactions: [MessageReaction]
    let waiting: Bool
    let notSent: Bool
}

// MARK: - Groups

struct GroupMember: Identifiable, Hashable, Sendable {
    var id: String { owner }
    let owner: String
    let name: String
    let you: Bool
    let admin: Bool
    let contact: Bool
    let verified: Bool
}

struct GroupDetail: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let status: String
    let invitedBy: String?
    let members: [GroupMember]
    let meAdmin: Bool
    let canAdd: Bool
    let addBy: String
    let max: Int
    let unverified: Int
    let large: Bool
    let refused: Int64
    let refusedWhy: String?
}

// MARK: - Message Requests

struct HeldMessage: Identifiable, Hashable, Sendable {
    var id: String { "\(ts)-\(body.prefix(16))" }
    let ts: Int64
    let body: String
    let file: String?
}

struct MsgRequest: Identifiable, Hashable, Sendable {
    let id: String
    let fingerprint: String
    let received: Int64
    let held: [HeldMessage]
    let name: String
}

// MARK: - Agents

struct AgentAsk: Identifiable, Hashable, Sendable {
    let id: String
    let from: String
    let scope: String
    let note: String
    let summary: String?
    let status: String
    let by: String?
    let typed: [String: String]
    let expires: Int64
    let amountCents: Int64?
    let received: Int64
    let forwarded: Bool
}

struct AgentGrant: Identifiable, Hashable, Sendable {
    var id: String { agent }
    let agent: String
    let scopes: [String]
    let typedOnly: Bool
    let expires: Int64
    let maxCents: Int64?
    let autoBelowCents: Int64?
    let perHour: Int
    let dailyCents: Int64?
}

struct AgentLogEntry: Identifiable, Hashable, Sendable {
    var id: Int64 { seq }
    let seq: Int64
    let ts: Int64
    let event: String
    let agent: String
    let detail: String
    let hash: String
}

struct AgentsState: Sendable {
    let approver: Bool
    let grants: [AgentGrant]
    let requests: [AgentAsk]
    let log: [AgentLogEntry]
    let logOk: Bool?
}

// MARK: - QR Matrix

struct QRMatrix: Decodable, Sendable {
    let size: Int
    let rows: [String]
}

// MARK: - JSON Parsers (matching Model.kt exactly)

enum ModelParser {
    private static func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        return 0
    }

    private static func int64Val(_ v: Any?) -> Int64 {
        if let i = v as? Int64 { return i }
        if let i = v as? Int { return Int64(i) }
        if let n = v as? NSNumber { return n.int64Value }
        return 0
    }

    private static func int64Opt(_ v: Any?) -> Int64? {
        if v == nil || v is NSNull { return nil }
        return int64Val(v)
    }

    private static func boolVal(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return false
    }

    private static func strOpt(_ v: Any?) -> String? {
        if v == nil || v is NSNull { return nil }
        return v as? String
    }

    static func parseOverview(_ o: [String: Any]) -> Overview {
        let meObj = o["me"] as? [String: Any] ?? [:]
        let meDevices = (meObj["device_list"] as? [[String: Any]] ?? []).map { d in
            DeviceInfo(
                id: d["id"] as? String ?? "",
                isThis: boolVal(d["this"]),
                approver: boolVal(d["approver"])
            )
        }
        let me = MeInfo(
            fingerprint: meObj["fingerprint"] as? String ?? "",
            card: meObj["card"] as? String ?? "",
            devices: intVal(meObj["devices"]),
            deviceList: meDevices,
            listVersion: int64Val(meObj["list_version"]),
            approver: boolVal(meObj["approver"]),
            name: meObj["name"] as? String ?? ""
        )

        let contacts = (o["contacts"] as? [[String: Any]] ?? []).map { c in
            let devs = (c["device_list"] as? [[String: Any]] ?? []).map { d in
                ContactDevice(
                    id: d["id"] as? String ?? "",
                    lastHeard: int64Val(d["last_heard"])
                )
            }
            return Contact(
                name: c["name"] as? String ?? "",
                verified: boolVal(c["verified"]),
                fingerprint: c["fingerprint"] as? String ?? "",
                devices: intVal(c["devices"]),
                unread: intVal(c["unread"]),
                last: strOpt(c["last"]),
                lastTs: int64Val(c["last_ts"]),
                agent: boolVal(c["agent"]),
                deviceList: devs,
                keyChanged: int64Val(c["key_changed"]),
                verifiedAt: int64Val(c["verified_at"]),
                unsent: intVal(c["unsent"])
            )
        }

        let groups = (o["groups"] as? [[String: Any]] ?? []).map { g in
            GroupSummary(
                id: g["id"] as? String ?? "",
                name: g["name"] as? String ?? "",
                members: intVal(g["members"]),
                unread: intVal(g["unread"]),
                status: g["status"] as? String ?? "",
                invitedBy: strOpt(g["invited_by"]),
                unverified: intVal(g["unverified"]),
                large: boolVal(g["large"]),
                last: strOpt(g["last"]),
                lastTs: int64Val(g["last_ts"])
            )
        }

        return Overview(
            me: me,
            contacts: contacts,
            groups: groups,
            requests: intVal(o["requests"]),
            relay: o["relay"] as? String ?? ""
        )
    }

    static func parseMessages(_ arr: [[String: Any]]) -> [Message] {
        arr.map { m in
            let fileObj = m["file"] as? [String: Any]
            let replyObj = m["reply"] as? [String: Any]
            let quote = replyObj.map { r in
                MessageQuote(
                    id: r["id"] as? String ?? "",
                    out: boolVal(r["out"]),
                    from: strOpt(r["from"]),
                    text: r["text"] as? String ?? "",
                    deleted: boolVal(r["deleted"])
                )
            }
            let reactions = (m["reactions"] as? [[String: Any]] ?? []).map { r in
                MessageReaction(
                    emoji: r["emoji"] as? String ?? "",
                    count: intVal(r["count"]),
                    mine: boolVal(r["mine"])
                )
            }
            return Message(
                id: m["id"] as? String ?? "",
                out: boolVal(m["out"]),
                ts: int64Val(m["ts"]),
                body: m["body"] as? String ?? "",
                edited: boolVal(m["edited"]),
                deleted: boolVal(m["deleted"]),
                from: strOpt(m["from"]),
                fromVerified: boolVal(m["from_verified"]),
                fileName: fileObj?["name"] as? String,
                fileSize: int64Val(fileObj?["size"]),
                reply: quote,
                reactions: reactions,
                waiting: boolVal(m["waiting"]),
                notSent: boolVal(m["not_sent"])
            )
        }
    }

    static func parseGroup(_ o: [String: Any]) -> GroupDetail {
        let members = (o["members"] as? [[String: Any]] ?? []).map { m in
            GroupMember(
                owner: m["owner"] as? String ?? "",
                name: m["name"] as? String ?? "",
                you: boolVal(m["you"]),
                admin: boolVal(m["admin"]),
                contact: boolVal(m["contact"]),
                verified: boolVal(m["verified"])
            )
        }
        return GroupDetail(
            id: o["id"] as? String ?? "",
            name: o["name"] as? String ?? "",
            status: o["status"] as? String ?? "",
            invitedBy: strOpt(o["invited_by"]),
            members: members,
            meAdmin: boolVal(o["me_admin"]),
            canAdd: boolVal(o["can_add"]),
            addBy: o["add_by"] as? String ?? "",
            max: intVal(o["max"]),
            unverified: intVal(o["unverified"]),
            large: boolVal(o["large"]),
            refused: int64Val(o["refused"]),
            refusedWhy: strOpt(o["refused_why"])
        )
    }

    static func parseRequests(_ arr: [[String: Any]]) -> [MsgRequest] {
        arr.map { r in
            let held = (r["held"] as? [[String: Any]] ?? []).map { h in
                HeldMessage(
                    ts: int64Val(h["ts"]),
                    body: h["body"] as? String ?? "",
                    file: strOpt(h["file"])
                )
            }
            return MsgRequest(
                id: r["id"] as? String ?? "",
                fingerprint: r["fingerprint"] as? String ?? "",
                received: int64Val(r["received"]),
                held: held,
                name: r["name"] as? String ?? ""
            )
        }
    }

    static func parseAgents(_ o: [String: Any]) -> AgentsState {
        let grants = (o["grants"] as? [[String: Any]] ?? []).map { g in
            AgentGrant(
                agent: g["agent"] as? String ?? "",
                scopes: g["scopes"] as? [String] ?? [],
                typedOnly: boolVal(g["typed_only"]),
                expires: int64Val(g["expires"]),
                maxCents: int64Opt(g["max_cents"]),
                autoBelowCents: int64Opt(g["auto_below_cents"]),
                perHour: intVal(g["per_hour"]),
                dailyCents: int64Opt(g["daily_cents"])
            )
        }
        let requests = (o["requests"] as? [[String: Any]] ?? []).map { r in
            var typed: [String: String] = [:]
            if let t = r["typed"] as? [String: Any] {
                for (k, v) in t {
                    if let sv = v as? String { typed[k] = sv }
                    else { typed[k] = "\(v)" }
                }
            }
            return AgentAsk(
                id: r["id"] as? String ?? "",
                from: r["from"] as? String ?? "",
                scope: r["scope"] as? String ?? "",
                note: r["note"] as? String ?? "",
                summary: strOpt(r["summary"]),
                status: r["status"] as? String ?? "",
                by: strOpt(r["by"]),
                typed: typed,
                expires: int64Val(r["expires"]),
                amountCents: int64Opt(r["amount_cents"]),
                received: int64Val(r["received"]),
                forwarded: boolVal(r["forwarded"])
            )
        }
        let log = (o["log"] as? [[String: Any]] ?? []).map { e in
            AgentLogEntry(
                seq: int64Val(e["seq"]),
                ts: int64Val(e["ts"]),
                event: e["event"] as? String ?? "",
                agent: e["agent"] as? String ?? "",
                detail: e["detail"] as? String ?? "",
                hash: e["hash"] as? String ?? ""
            )
        }
        let logOk: Bool? = (o["log_ok"] == nil || o["log_ok"] is NSNull) ? nil : boolVal(o["log_ok"])
        return AgentsState(
            approver: boolVal(o["approver"]),
            grants: grants,
            requests: requests,
            log: log,
            logOk: logOk
        )
    }
}
