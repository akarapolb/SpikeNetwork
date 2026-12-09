import Foundation
import LocalAuthentication
import Security
import UIKit
import UniformTypeIdentifiers

/// Copies high-sensitivity secrets (recovery keys, device link codes) to the local clipboard only,
/// disabling Handoff/Universal Clipboard sync and auto-expiring after `expiresIn` seconds (OWASP MASVS-STORAGE).
enum SecureClipboard {
    static func copySensitive(_ text: String, expiresIn: TimeInterval = 120) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(expiresIn),
            ]
        )
    }
}

/// Face ID / Touch ID unlock backed by the iOS Keychain (see `docs/ios-plan.md` §3).
///
/// The passphrase is stored as a `ThisDeviceOnly` generic password (never synced to iCloud Keychain
/// or backups) protected by `.biometryCurrentSet` on real hardware so enrolling a new face/finger
/// invalidates it. On the Simulator (which has no device passcode), it falls back to explicit
/// `LAContext` biometric evaluation + `WhenUnlockedThisDeviceOnly` so Face ID testing works cleanly.
enum KeychainLock {
    private static let service = "network.spike.connect.passphrase"
    private static let account = "vault"
    private static let enabledKey = "spike_biometry_enabled"

    static var biometryLabel: String {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "Face ID"
        }
        switch ctx.biometryType {
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Face ID"
        }
    }

    static var biometryIcon: String {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "faceid"
        }
        switch ctx.biometryType {
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "faceid"
        }
    }

    static var isAvailable: Bool {
        let ctx = LAContext()
        var err: NSError?
        return ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func save(passphrase: String) throws {
        delete()
        guard let data = passphrase.data(using: .utf8) else {
            throw BridgeError(message: "Could not encode passphrase.")
        }

        #if targetEnvironment(simulator)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        #else
        var cfError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            &cfError
        ) else {
            throw BridgeError(message: "Could not configure Keychain access control.")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessControl as String: access,
            kSecValueData as String: data,
        ]
        #endif

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw BridgeError(message: "Could not store passphrase in Keychain (code \(status)).")
        }
        UserDefaults.standard.set(true, forKey: enabledKey)
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.set(false, forKey: enabledKey)
    }

    static func readPassphrase() async throws -> String {
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Use passphrase instead"

        #if targetEnvironment(simulator)
        let ok = try await ctx.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "Unlock Spike"
        )
        guard ok else {
            throw BridgeError(message: "Authentication was cancelled.")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        #else
        ctx.localizedReason = "Unlock Spike"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: ctx,
        ]
        #endif

        return try await Task.detached(priority: .userInitiated) {
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecUserCanceled || status == errSecAuthFailed {
                throw BridgeError(message: "cancelled")
            }
            guard status == errSecSuccess,
                  let data = item as? Data,
                  let text = String(data: data, encoding: .utf8) else {
                if status == errSecItemNotFound {
                    KeychainLock.delete()
                    throw BridgeError(message: "Biometric key was reset. Use your passphrase.")
                }
                throw BridgeError(message: "Could not read Keychain item (code \(status)).")
            }
            return text
        }.value
    }
}
