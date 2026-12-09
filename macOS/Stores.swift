import Foundation
import CryptoKit
import Security
import os
import OpenDirectory

enum Support {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacUnlock", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
}

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String { "Keychain error \(status)" }
}

/// Generic-password items in the data-protection keychain, this device only.
enum Keychain {
    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecUseDataProtectionKeychain as String: true]
    }

    static func set(_ data: Data, service: String, account: String) throws {
        SecItemDelete(query(service, account) as CFDictionary)
        var q = query(service, account)
        q[kSecValueData as String] = data
        // Readable while the screen is locked, but only after the first login since boot (spike S3 verifies this).
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func get(service: String, account: String) throws -> Data? {
        var q = query(service, account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return out as? Data
    }

    static func delete(service: String, account: String) {
        SecItemDelete(query(service, account) as CFDictionary)
    }
}

/// The Mac user's password. Never logged, never sent anywhere.
enum PasswordStore {
    private static let service = "com.macunlock.password"
    static func save(_ password: String) throws { try Keychain.set(Data(password.utf8), service: service, account: NSUserName()) }
    static func read() throws -> String? {
        try Keychain.get(service: service, account: NSUserName()).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func clear() { Keychain.delete(service: service, account: NSUserName()) }

    /// Checks the password against the local account without ever putting it in argv or logs.
    static func verify(_ password: String) -> Bool {
        guard let node = try? ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        else { return false }
        return (try? record.verifyPassword(password)) != nil
    }
}

/// Identity of this Mac: a random ID and a Secure Enclave signing key (key blob kept in the keychain).
struct MacIdentity {
    let id: UUID
    let key: SecureEnclave.P256.Signing.PrivateKey
    let name: String

    static func loadOrCreate() throws -> MacIdentity {
        let svc = "com.macunlock.identity"
        let id: UUID
        if let d = try Keychain.get(service: svc, account: "id"), let s = String(data: d, encoding: .utf8), let u = UUID(uuidString: s) {
            id = u
        } else {
            id = UUID(); try Keychain.set(Data(id.uuidString.utf8), service: svc, account: "id")
        }
        let key: SecureEnclave.P256.Signing.PrivateKey
        if let d = try Keychain.get(service: svc, account: "key") {
            key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d)
        } else {
            key = try SecureEnclave.P256.Signing.PrivateKey()
            try Keychain.set(key.dataRepresentation, service: svc, account: "key")
        }
        return MacIdentity(id: id, key: key, name: Host.current().localizedName ?? "Mac")
    }
}

/// Public keys only, so a plain JSON file is fine.
struct PairedDevice: Codable, Identifiable, Equatable {
    var id: UUID          // deviceID
    var name: String
    var approvalKey: Data
    var presenceKey: Data
}

struct DeviceStore {
    private let url = Support.dir.appendingPathComponent("devices.json")
    func load() -> [PairedDevice] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
    }
    func save(_ devices: [PairedDevice]) throws {
        try JSONEncoder().encode(devices).write(to: url, options: .atomic)
    }
}

struct AuditEntry: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var text: String
}

/// Append-only log of unlocks, locks and failures. Never put secrets in `text`.
@MainActor @Observable final class AuditLog {
    private(set) var recent: [AuditEntry] = []
    private let logger = Logger(subsystem: "com.macunlock", category: "audit")
    private let url = Support.dir.appendingPathComponent("audit.jsonl")

    init() {
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            recent = text.split(separator: "\n").suffix(50).compactMap {
                try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8))
            }
        }
    }

    func record(_ text: String) {
        logger.info("\(text, privacy: .public)")
        let entry = AuditEntry(text: text)
        recent.append(entry); if recent.count > 50 { recent.removeFirst() }
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: line)
        } else { try? line.write(to: url) }
    }
}
