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

/// Generic-password items in the login keychain. The data-protection keychain needs a restricted entitlement
/// that a free Personal Team does not get (error -34018), so see D23.
enum Keychain {
    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ data: Data, service: String, account: String) throws {
        SecItemDelete(query(service, account) as CFDictionary)
        var q = query(service, account)
        q[kSecValueData as String] = data
        // Login keychain stays unlocked while the screen is locked; spike S3 verifies reads at the lock screen.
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

/// A paired Garmin watch (D30). Its HMAC secret lives in the Keychain, not in this file.
struct PairedWatch: Codable, Identifiable, Equatable {
    var id: UUID          // watchID
    var name: String
}

struct WatchStore {
    private let url = Support.dir.appendingPathComponent("watches.json")
    private static let service = "com.macunlock.watch"
    func load() -> [PairedWatch] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PairedWatch].self, from: $0) } ?? []
    }
    func save(_ watches: [PairedWatch]) throws {
        try JSONEncoder().encode(watches).write(to: url, options: .atomic)
    }
    func secret(_ id: UUID) throws -> Data? { try Keychain.get(service: Self.service, account: id.uuidString) }
    func setSecret(_ secret: Data, for id: UUID) throws { try Keychain.set(secret, service: Self.service, account: id.uuidString) }
    func deleteSecret(_ id: UUID) { Keychain.delete(service: Self.service, account: id.uuidString) }
}

struct AuditEntry: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var text: String
}

/// Append-only log of unlocks, locks and failures. Never put secrets in `text`.
@MainActor @Observable final class AuditLog {
    /// Off for now: entries still go to the system log (Console, category "audit"). Set to true to write audit.jsonl again.
    static let writesFile = false
    private let logger = Logger(subsystem: "com.macunlock", category: "audit")
    private let url = Support.dir.appendingPathComponent("audit.jsonl")

    func record(_ text: String) {
        logger.info("\(text, privacy: .public)")
        guard Self.writesFile else { return }
        let entry = AuditEntry(text: text)
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: line)
        } else { try? line.write(to: url) }
    }
}
