import Foundation
import SpikeEngine

/// An error returned by the Rust engine, whose message is meant to be shown to the user.
struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Thread-safe Swift wrapper around the `spike-ios` C ABI (`SpikeEngine.xcframework`).
///
/// Mirrors Android's `Bridge.kt`: every command goes through `spike_call(engine, command, args_json)`
/// and returns JSON `{"ok": ...}` or `{"err": "..."}`. Keys never cross this boundary.
final class Bridge: @unchecked Sendable {
    static let shared = Bridge()

    private let lock = NSLock()
    private var engine: OpaquePointer?

    private init() {}

    deinit {
        close()
    }

    /// Ensures the Rust engine is opened on `Application Support/spike` (excluded from iCloud backup).
    func ensureOpen(customDirectory: URL? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        if engine != nil { return }

        let dir: URL
        if let customDirectory {
            dir = customDirectory
        } else {
            let base = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            dir = base.appendingPathComponent("spike", isDirectory: true)
        }

        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(resourceValues)

        let opened = dir.path.withCString { cPath in
            spike_open(cPath)
        }
        guard let opened else {
            throw BridgeError(message: "Could not open the Spike engine.")
        }
        engine = opened
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if let e = engine {
            spike_close(e)
            engine = nil
        }
    }

    private func currentEngine() throws -> OpaquePointer {
        try ensureOpen()
        lock.lock()
        defer { lock.unlock() }
        guard let e = engine else {
            throw BridgeError(message: "The engine is not open.")
        }
        return e
    }

    /// Calls a Rust bridge command off the main actor and returns raw decoded JSON (`ok` value, or `nil` if `null`).
    func call(_ command: String, args: [String: Any] = [:]) async throws -> Any? {
        let eng = try currentEngine()
        let argsJSON: String
        if args.isEmpty {
            argsJSON = "{}"
        } else {
            let data = try JSONSerialization.data(withJSONObject: args, options: [])
            argsJSON = String(data: data, encoding: .utf8) ?? "{}"
        }

        let rawJSON: String = await Task.detached(priority: .userInitiated) {
            command.withCString { cCmd in
                argsJSON.withCString { cArgs in
                    guard let ptr = spike_call(eng, cCmd, cArgs) else {
                        return #"{"err":"engine returned empty response"}"#
                    }
                    defer { spike_free_string(ptr) }
                    return String(cString: ptr)
                }
            }
        }.value

        guard let data = rawJSON.data(using: .utf8),
              let envelope = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw BridgeError(message: "Invalid response from engine.")
        }
        if let err = envelope["err"] as? String {
            throw BridgeError(message: err)
        }
        let ok = envelope["ok"]
        if ok is NSNull {
            return nil
        }
        return ok
    }

    func obj(_ command: String, args: [String: Any] = [:]) async throws -> [String: Any] {
        guard let dict = try await call(command, args: args) as? [String: Any] else {
            throw BridgeError(message: "Expected object from '\(command)'.")
        }
        return dict
    }

    func arr(_ command: String, args: [String: Any] = [:]) async throws -> [[String: Any]] {
        guard let list = try await call(command, args: args) as? [[String: Any]] else {
            throw BridgeError(message: "Expected list from '\(command)'.")
        }
        return list
    }

    func str(_ command: String, args: [String: Any] = [:]) async throws -> String {
        guard let value = try await call(command, args: args) as? String else {
            throw BridgeError(message: "Expected text from '\(command)'.")
        }
        return value
    }

    func decode<T: Decodable>(_ type: T.Type, command: String, args: [String: Any] = [:]) async throws -> T {
        let value = try await call(command, args: args)
        guard let value else {
            throw BridgeError(message: "Empty result from '\(command)'.")
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [])
        let decoder = JSONDecoder()
        return try decoder.decode(T.self, from: data)
    }
}
