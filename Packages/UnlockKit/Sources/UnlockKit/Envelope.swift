import Foundation
import CryptoKit

public enum UnlockError: Error, Equatable {
    case unsupportedVersion(UInt8)
    case wrongMessageType
    case badSignature
    case malformed
    case expired
    case notYetValid
    case replayed
    case unexpectedParty
    case digestMismatch
    case chunkError
}

public func randomNonce() -> Data { Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }) }

/// Anything that can sign: software keys (tests) and Secure Enclave keys (device).
public protocol MessageSigner {
    var publicKey: P256.Signing.PublicKey { get }
    func sign(_ data: Data) throws -> Data
}

extension P256.Signing.PrivateKey: MessageSigner {
    public func sign(_ data: Data) throws -> Data { try signature(for: data).rawRepresentation }
}
extension SecureEnclave.P256.Signing.PrivateKey: MessageSigner {
    public func sign(_ data: Data) throws -> Data { try signature(for: data).rawRepresentation }
}

enum Codec {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .secondsSince1970; return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()
}

/// Versioned, signed container. The signature covers version + type + payload bytes,
/// so the payload is verified as received and never re-encoded.
public struct Envelope: Codable, Equatable, Sendable {
    public var version: UInt8
    public var type: MessageType
    public var payload: Data
    public var signature: Data

    private static func signedBytes(_ version: UInt8, _ type: MessageType, _ payload: Data) -> Data {
        Data([version, type.rawValue]) + payload
    }

    public static func seal<M: WireMessage>(_ message: M, signer: some MessageSigner) throws -> Envelope {
        let payload = try Codec.encoder.encode(message)
        let sig = try signer.sign(signedBytes(protocolVersion, M.type, payload))
        return Envelope(version: protocolVersion, type: M.type, payload: payload, signature: sig)
    }

    /// Verifies version, type and signature, then decodes. Nothing is decoded before the signature checks out.
    public func open<M: WireMessage>(_ type: M.Type, signedBy key: P256.Signing.PublicKey) throws -> M {
        guard version == protocolVersion else { throw UnlockError.unsupportedVersion(version) }
        guard self.type == M.type else { throw UnlockError.wrongMessageType }
        guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
              key.isValidSignature(sig, for: Self.signedBytes(version, self.type, payload))
        else { throw UnlockError.badSignature }
        guard let message = try? Codec.decoder.decode(M.self, from: payload) else { throw UnlockError.malformed }
        return message
    }

    /// UNVERIFIED hints from the payload, only for choosing which stored key to verify with.
    /// Never trust these before `open` succeeds.
    public func unverifiedHints() -> (deviceID: UUID, challengeDigest: Data?)? {
        struct Hints: Decodable { var deviceID: UUID; var challengeDigest: Data? }
        guard let h = try? Codec.decoder.decode(Hints.self, from: payload) else { return nil }
        return (h.deviceID, h.challengeDigest)
    }

    public func encoded() throws -> Data { try Codec.encoder.encode(self) }
    public static func decode(_ data: Data) throws -> Envelope {
        guard let e = try? Codec.decoder.decode(Envelope.self, from: data) else { throw UnlockError.malformed }
        return e
    }
}
