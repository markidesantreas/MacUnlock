import Foundation
import CryptoKit
import LocalAuthentication
import Security

struct KeyError: Error, CustomStringConvertible {
    let description: String
}

/// The phone's two Secure Enclave keys, created at first pairing and shared by every paired Mac.
/// - approval: needs Face ID for every use and is invalidated if enrolled faces change.
/// - presence: usable while the phone is unlocked (lock commands, unlock requests).
enum PhoneKeys {
    private static let service = "com.macunlock.keys"

    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) -> Data? {
        var q = item(account); q[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private static func write(_ data: Data, _ account: String) throws {
        SecItemDelete(item(account) as CFDictionary)
        var q = item(account)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let s = SecItemAdd(q as CFDictionary, nil)
        guard s == errSecSuccess else { throw KeyError(description: "Keychain error \(s)") }
    }

    private static func accessControl(_ flags: SecAccessControlCreateFlags) throws -> SecAccessControl {
        var err: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &err)
        else { throw KeyError(description: "Access control: \(err?.takeRetainedValue().localizedDescription ?? "unknown")") }
        return ac
    }

    static var hasKeys: Bool { read("approval") != nil && read("presence") != nil }

    static func createIfNeeded() throws {
        guard SecureEnclave.isAvailable else { throw KeyError(description: "This device has no Secure Enclave (simulator?).") }
        if hasKeys { return }
        let a = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl([.privateKeyUsage, .biometryCurrentSet]))
        let p = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl([.privateKeyUsage]))
        try write(a.dataRepresentation, "approval")
        try write(p.dataRepresentation, "presence")
    }

    /// Prompts for Face ID up front (the implicit prompt during signing doesn't show reliably), then the
    /// key uses that already-evaluated context, so it's still one Face ID per approval.
    /// `reuseWithin` > 0 reuses the last Face ID-evaluated context for that many seconds (D25); 0 asks every time.
    @MainActor static func approvalAfterFaceID(reason: String, reuseWithin: TimeInterval) async throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard let d = read("approval") else { throw KeyError(description: "No approval key") }
        if let l = lastAuth, Date().timeIntervalSince(l.at) < reuseWithin {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d, authenticationContext: l.ctx)
        }
        let ctx = LAContext()
        try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        lastAuth = (ctx, Date())
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d, authenticationContext: ctx)
    }
    @MainActor private static var lastAuth: (ctx: LAContext, at: Date)?

    /// `reason` is shown in the Face ID prompt.
    static func approval(reason: String) throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard let d = read("approval") else { throw KeyError(description: "No approval key") }
        let ctx = LAContext(); ctx.localizedReason = reason
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d, authenticationContext: ctx)
    }

    static func presence() throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard let d = read("presence") else { throw KeyError(description: "No presence key") }
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d)
    }

    /// Stable ID for this phone as seen by Macs.
    static var deviceID: UUID {
        if let s = UserDefaults.standard.string(forKey: "deviceID"), let u = UUID(uuidString: s) { return u }
        let u = UUID(); UserDefaults.standard.set(u.uuidString, forKey: "deviceID"); return u
    }
}

struct PairedMac: Codable, Identifiable, Equatable {
    var id: UUID          // macID
    var name: String
    var macKey: Data

    static func load() -> [PairedMac] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) } ?? []
    }
    static func save(_ macs: [PairedMac]) throws {
        // Application Support doesn't exist on a fresh iOS install; without this the write fails silently.
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(macs).write(to: url, options: .atomic)
    }
    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("macs.json")
    }
}
