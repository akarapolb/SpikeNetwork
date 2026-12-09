import XCTest
@testable import SpikeConnect

final class SpikeConnectTests: XCTestCase {

    // MARK: - UAT-01: Identity Lifecycle, Auth Lockout, Backup & Core Features

    func testEngineCreateLockUnlockAndOverview() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spike-ios-xctest-\(UUID().uuidString)", isDirectory: true)
        defer {
            Bridge.shared.close()
            try? FileManager.default.removeItem(at: dir)
        }

        Bridge.shared.close()
        try Bridge.shared.ensureOpen(customDirectory: dir)

        let initial = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
        XCTAssertFalse(initial.exists)
        XCTAssertFalse(initial.unlocked)

        // Security check: weak passphrase (< 10 chars) must be rejected
        do {
            _ = try await Bridge.shared.call("create_identity", args: ["passphrase": "short"])
            XCTFail("Expected weak passphrase to be rejected")
        } catch is BridgeError {
            // expected
        }

        _ = try await Bridge.shared.call("create_identity", args: ["passphrase": "correct-horse-battery-staple"])

        let afterCreate = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
        XCTAssertTrue(afterCreate.exists)
        XCTAssertTrue(afterCreate.unlocked)

        let ovObj = try await Bridge.shared.obj("overview")
        let overview = ModelParser.parseOverview(ovObj)
        XCTAssertFalse(overview.me.fingerprint.isEmpty)
        XCTAssertFalse(overview.me.card.isEmpty)
        XCTAssertEqual(overview.me.devices, 1)

        let qr = try await Bridge.shared.decode(QRMatrix.self, command: "qr_matrix", args: ["text": overview.me.card])
        XCTAssertGreaterThan(qr.size, 20)
        XCTAssertEqual(qr.rows.count, qr.size)

        // Lock & verify privileged endpoints refuse access while locked
        _ = try await Bridge.shared.call("lock")
        let locked = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
        XCTAssertTrue(locked.exists)
        XCTAssertFalse(locked.unlocked)

        for privileged in ["overview", "agents", "own_notes", "message_requests"] {
            do {
                _ = try await Bridge.shared.call(privileged)
                XCTFail("Expected '\(privileged)' to fail while locked")
            } catch is BridgeError {
                // expected
            }
        }

        // Security check: wrong passphrase must fail cleanly
        do {
            _ = try await Bridge.shared.call("unlock", args: ["passphrase": "wrong-passphrase-1234"])
            XCTFail("Expected wrong passphrase to fail")
        } catch is BridgeError {
            // expected
        }

        _ = try await Bridge.shared.call("unlock", args: ["passphrase": "correct-horse-battery-staple"])
        let unlocked = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
        XCTAssertTrue(unlocked.unlocked)

        // Change passphrase and verify old passphrase no longer works
        _ = try await Bridge.shared.call("change_passphrase", args: [
            "old": "correct-horse-battery-staple",
            "new": "second-passphrase-for-ios-test",
        ])
        _ = try await Bridge.shared.call("lock")
        do {
            _ = try await Bridge.shared.call("unlock", args: ["passphrase": "correct-horse-battery-staple"])
            XCTFail("Expected old passphrase to fail after change")
        } catch is BridgeError {
            // expected
        }
        _ = try await Bridge.shared.call("unlock", args: ["passphrase": "second-passphrase-for-ios-test"])
        let relocked = try await Bridge.shared.decode(AppStatusDTO.self, command: "app_status")
        XCTAssertTrue(relocked.unlocked)

        // Set profile name & verify overview reflects it
        _ = try await Bridge.shared.call("set_profile_name", args: ["name": "iPhone User"])
        let ov2 = ModelParser.parseOverview(try await Bridge.shared.obj("overview"))
        XCTAssertEqual(ov2.me.name, "iPhone User")

        // Verify agents & action types endpoints parse cleanly
        let ag = ModelParser.parseAgents(try await Bridge.shared.obj("agents"))
        XCTAssertTrue(ag.approver)
        let actionTypes = try await Bridge.shared.arr("action_types")
        XCTAssertFalse(actionTypes.isEmpty)

        // Verify presence share toggle round-trips
        _ = try await Bridge.shared.call("set_presence_share", args: [
            "receipts": true,
            "online": false,
            "typing": true,
        ])
        let pres = try await Bridge.shared.obj("presence_share")
        XCTAssertEqual(pres["receipts"] as? Bool, true)
        XCTAssertEqual(pres["online"] as? Bool, false)
        XCTAssertEqual(pres["typing"] as? Bool, true)

        // Verify encrypted backup export + tamper & wrong-key resistance
        let recoveryKey = try await Bridge.shared.str("backup_new_key")
        XCTAssertGreaterThanOrEqual(recoveryKey.count, 10)
        let backupPath = dir.appendingPathComponent("test.spikebackup").path
        let savedPath = try await Bridge.shared.str("backup_export", args: [
            "passphrase": recoveryKey,
            "history": true,
            "path": backupPath,
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPath))

        // Tamper 1 byte in backup ciphertext and verify fresh engine refuses it
        var tampered = try Data(contentsOf: URL(fileURLWithPath: savedPath))
        XCTAssertGreaterThan(tampered.count, 32)
        tampered[tampered.count - 5] ^= 0xFF
        let tamperedPath = dir.appendingPathComponent("tampered.spikebackup").path
        try tampered.write(to: URL(fileURLWithPath: tamperedPath))

        let restoreDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spike-ios-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: restoreDir) }
        Bridge.shared.close()
        try Bridge.shared.ensureOpen(customDirectory: restoreDir)

        // Wrong key on valid backup -> refused
        do {
            _ = try await Bridge.shared.call("backup_open", args: ["path": savedPath, "passphrase": "wrong-recovery-key-999"])
            XCTFail("Expected wrong recovery key to fail")
        } catch is BridgeError {
            // expected
        }

        // Valid key on tampered backup -> AEAD authentication failure
        do {
            _ = try await Bridge.shared.call("backup_open", args: ["path": tamperedPath, "passphrase": recoveryKey])
            XCTFail("Expected tampered backup to fail integrity check")
        } catch is BridgeError {
            // expected
        }

        // Valid key on untouched backup -> opens cleanly with summary
        let summary = try await Bridge.shared.decode(BackupSummaryDTO.self, command: "backup_open", args: [
            "path": savedPath,
            "passphrase": recoveryKey,
        ])
        XCTAssertEqual(summary.contacts, 0)
        _ = try await Bridge.shared.call("backup_cancel")
    }

    // MARK: - SEC-01: Transport Policy, Injection Resilience & FFI Safety

    func testSecurityPoliciesAndBoundaryResilience() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spike-ios-sec-\(UUID().uuidString)", isDirectory: true)
        defer {
            Bridge.shared.close()
            try? FileManager.default.removeItem(at: dir)
        }
        Bridge.shared.close()
        try Bridge.shared.ensureOpen(customDirectory: dir)
        _ = try await Bridge.shared.call("create_identity", args: ["passphrase": "security-test-passphrase-99"])

        // 1. Plain ws:// to non-loopback host must be refused by default
        _ = try await Bridge.shared.call("set_allow_insecure", args: ["allow": false])
        _ = try await Bridge.shared.call("set_relay", args: ["url": "ws://untrusted.example.com:8787"])
        do {
            _ = try await Bridge.shared.str("test_relay")
            XCTFail("Expected non-loopback plain ws:// to be refused")
        } catch let err as BridgeError {
            XCTAssertFalse(err.message.isEmpty)
        }

        // 2. PushManager refuses plaintext http:// to non-loopback host
        do {
            try await PushManager.shared.registerWithGateway(baseURL: "http://evil.example.com:8790")
            XCTFail("Expected non-loopback http:// push gateway to be refused")
        } catch let err as BridgeError {
            XCTAssertTrue(err.message.contains("https://"))
        }

        // 3. Unknown commands & path-traversal / SQLi-like arguments fail safely without panic
        do {
            _ = try await Bridge.shared.call("nonexistent_command", args: ["x": "'; DROP TABLE messages;--"])
            XCTFail("Expected unknown command error")
        } catch is BridgeError {
            // expected
        }

        // 4. Invalid device card rejected cleanly
        do {
            _ = try await Bridge.shared.call("add_contact", args: ["name": "../evil", "card": "spike2:not-valid-hex"])
            XCTFail("Expected invalid card to be rejected")
        } catch is BridgeError {
            // expected
        }

        // 5. Call ICE servers & own notes endpoints safe when offline
        let ice = try await Bridge.shared.arr("call_ice_servers")
        XCTAssertNotNil(ice)
        let notes = try await Bridge.shared.arr("own_notes")
        XCTAssertEqual(notes.count, 0)
    }

    // MARK: - UAT-02: Call SAS Verification Code

    @MainActor
    func testCallSASCodeMatchesOrderInvariantDigest() {
        let sdpA = "v=0\r\na=fingerprint:sha-256 AA:BB:CC:DD\r\n"
        let sdpB = "v=0\r\na=fingerprint:sha-256 11:22:33:44\r\n"
        let codeAB = CallManager.computeSASCode(localSDP: sdpA, remoteSDP: sdpB)
        let codeBA = CallManager.computeSASCode(localSDP: sdpB, remoteSDP: sdpA)
        XCTAssertEqual(codeAB.count, 4)
        XCTAssertEqual(codeAB, codeBA)
    }

    // MARK: - UAT-03: End-to-End Relay Connectivity, Invite & Encrypted Messaging

    func testLocalRelayEndToEndUAT() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spike-ios-relay-uat-\(UUID().uuidString)", isDirectory: true)
        defer {
            Bridge.shared.close()
            try? FileManager.default.removeItem(at: dir)
        }
        Bridge.shared.close()
        try Bridge.shared.ensureOpen(customDirectory: dir)
        _ = try await Bridge.shared.call("create_identity", args: ["passphrase": "local-relay-uat-passphrase"])
        _ = try await Bridge.shared.call("set_allow_insecure", args: ["allow": true])
        _ = try await Bridge.shared.call("set_relay", args: ["url": "ws://127.0.0.1:8787"])

        guard let result = try? await Bridge.shared.str("test_relay") else {
            // Local relay not running in CI — skip network assertions cleanly
            return
        }
        XCTAssertTrue(result.contains("Connected to ws://127.0.0.1:8787"), "unexpected relay response: \(result)")

        // Create signed invite link on live relay
        let invite = try await Bridge.shared.str("create_invite")
        XCTAssertTrue(invite.hasPrefix("spikeinvite1:"), "unexpected invite: \(invite)")

        // If Alice demo card exists, test full E2EE send, edit, react, delete, group create
        if let aliceCard = try? String(contentsOfFile: "/tmp/spike-alice-card.txt", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !aliceCard.isEmpty {
            _ = try await Bridge.shared.call("add_contact", args: ["name": "Alice", "card": aliceCard])
            let ov = ModelParser.parseOverview(try await Bridge.shared.obj("overview"))
            let alice = try XCTUnwrap(ov.contacts.first(where: { $0.name == "Alice" }))
            XCTAssertFalse(alice.verified)

            _ = try await Bridge.shared.call("mark_verified", args: ["name": "Alice", "fingerprint": alice.fingerprint])
            _ = try await Bridge.shared.call("send", args: ["name": "Alice", "text": "UAT E2EE hello"])

            let msgs1 = ModelParser.parseMessages(try await Bridge.shared.arr("conversation", args: ["name": "Alice"]))
            XCTAssertEqual(msgs1.count, 1)
            XCTAssertEqual(msgs1[0].body, "UAT E2EE hello")

            // Edit + React + Delete round-trip
            let msgId = msgs1[0].id
            _ = try await Bridge.shared.call("edit_message", args: ["id": msgId, "text": "UAT E2EE edited"])
            _ = try await Bridge.shared.call("react", args: ["id": msgId, "emoji": "👍"])
            let msgs2 = ModelParser.parseMessages(try await Bridge.shared.arr("conversation", args: ["name": "Alice"]))
            XCTAssertEqual(msgs2[0].body, "UAT E2EE edited")
            XCTAssertTrue(msgs2[0].edited)
            XCTAssertEqual(msgs2[0].reactions.first?.emoji, "👍")

            _ = try await Bridge.shared.call("delete_message", args: ["id": msgId])
            let msgs3 = ModelParser.parseMessages(try await Bridge.shared.arr("conversation", args: ["name": "Alice"]))
            XCTAssertTrue(msgs3[0].deleted)

            // Create small group & send encrypted group message
            _ = try await Bridge.shared.call("group_create", args: [
                "name": "UAT Group",
                "members": ["Alice"],
                "any_can_add": false,
                "history_week": true,
            ])
            let ovGrp = ModelParser.parseOverview(try await Bridge.shared.obj("overview"))
            let grp = try XCTUnwrap(ovGrp.groups.first(where: { $0.name == "UAT Group" }))
            _ = try await Bridge.shared.call("group_send", args: ["id": grp.id, "text": "Hello UAT group"])
            let grpMsgs = ModelParser.parseMessages(try await Bridge.shared.arr("group_conversation", args: ["id": grp.id]))
            XCTAssertEqual(grpMsgs.count, 1)
            XCTAssertEqual(grpMsgs[0].body, "Hello UAT group")
        }
    }
}
