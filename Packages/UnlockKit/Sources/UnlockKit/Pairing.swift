import Foundation
import CryptoKit

public enum Pairing {
    /// Phone side: build the request. Envelope is signed by the approval key, presence key signs the proof.
    public static func makeRequest(macID: UUID, deviceID: UUID, token: Data, approval: some MessageSigner,
                                   presence: some MessageSigner, deviceName: String? = nil) throws -> Envelope {
        let ak = approval.publicKey.rawRepresentation
        let proof = try presence.sign(PairingRequest.proofInput(macID: macID, deviceID: deviceID, token: token, approvalKey: ak))
        return try Envelope.seal(PairingRequest(macID: macID, deviceID: deviceID, pairingToken: token, approvalKey: ak,
                                                presenceKey: presence.publicKey.rawRepresentation, presenceProof: proof,
                                                deviceName: deviceName),
                                 signer: approval)
    }

    /// Mac side: the request must carry the one-time token and prove possession of both new keys.
    public static func verifyRequest(_ env: Envelope, macID: UUID, token: Data) throws -> PairingRequest {
        // The approval key is inside the payload, so peek at it, then verify against that key.
        guard env.version == protocolVersion else { throw UnlockError.unsupportedVersion(env.version) }
        guard let r = try? Codec.decoder.decode(PairingRequest.self, from: env.payload),
              let ak = try? P256.Signing.PublicKey(rawRepresentation: r.approvalKey),
              let pk = try? P256.Signing.PublicKey(rawRepresentation: r.presenceKey)
        else { throw UnlockError.malformed }
        let r2 = try env.open(PairingRequest.self, signedBy: ak)
        guard r2.macID == macID, r2.pairingToken == token else { throw UnlockError.unexpectedParty }
        let input = PairingRequest.proofInput(macID: macID, deviceID: r2.deviceID, token: token, approvalKey: r2.approvalKey)
        guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: r2.presenceProof),
              pk.isValidSignature(sig, for: input) else { throw UnlockError.badSignature }
        return r2
    }

    /// 6-digit code both screens show. Same inputs on both sides give the same code.
    public static func confirmationCode(macKey: P256.Signing.PublicKey, approvalKey: P256.Signing.PublicKey,
                                        presenceKey: P256.Signing.PublicKey, token: Data) -> String {
        var h = SHA256()
        h.update(data: Data("macunlock-confirm-v1".utf8))
        for part in [macKey.rawRepresentation, approvalKey.rawRepresentation, presenceKey.rawRepresentation, token] {
            h.update(data: withUnsafeBytes(of: UInt32(part.count).bigEndian) { Data($0) })
            h.update(data: part)
        }
        let d = Array(h.finalize())
        let n = d.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06u", n)
    }
}
