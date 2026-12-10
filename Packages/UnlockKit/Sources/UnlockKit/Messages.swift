import Foundation

/// Wire-protocol version carried in every envelope.
public let protocolVersion: UInt8 = 1

public enum MessageType: UInt8, Codable, Sendable {
    case challenge = 1, approval, lockCommand, pairingRequest, pairingResponse, unlockRequest, presenceReport, macState
}

/// `dismiss`: the Mac was unlocked another way; the phone drops its card/notification. Never approvable.
public enum Action: String, Codable, Sendable { case unlock, lock, dismiss }

public protocol WireMessage: Codable, Equatable, Sendable {
    static var type: MessageType { get }
}

/// Mac -> phone. Signed by the Mac identity key.
public struct Challenge: WireMessage {
    public static let type = MessageType.challenge
    public static let lifetime: TimeInterval = 30
    public var macID: UUID
    public var deviceID: UUID
    public var action: Action
    public var nonce: Data
    public var issuedAt: Date
    public var expiresAt: Date

    public init(macID: UUID, deviceID: UUID, action: Action, nonce: Data, issuedAt: Date, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID; self.action = action
        self.nonce = nonce; self.issuedAt = issuedAt; self.expiresAt = expiresAt
    }

    public static func make(macID: UUID, deviceID: UUID, action: Action, now: Date = Date()) -> Challenge {
        Challenge(macID: macID, deviceID: deviceID, action: action, nonce: randomNonce(),
                  issuedAt: now, expiresAt: now.addingTimeInterval(lifetime))
    }
}

/// Phone -> Mac. Signed by the phone approval key (Face ID).
public struct Approval: WireMessage {
    public static let type = MessageType.approval
    public var macID: UUID
    public var deviceID: UUID
    /// SHA-256 of the exact Challenge payload bytes being answered.
    public var challengeDigest: Data
    public var approved: Bool

    public init(macID: UUID, deviceID: UUID, challengeDigest: Data, approved: Bool) {
        self.macID = macID; self.deviceID = deviceID
        self.challengeDigest = challengeDigest; self.approved = approved
    }
}

/// Phone -> Mac. Signed by the phone presence key.
public struct LockCommand: WireMessage {
    public static let type = MessageType.lockCommand
    public var macID: UUID
    public var deviceID: UUID
    public var nonce: Data
    public var issuedAt: Date
    public var expiresAt: Date

    public init(macID: UUID, deviceID: UUID, nonce: Data, issuedAt: Date, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID
        self.nonce = nonce; self.issuedAt = issuedAt; self.expiresAt = expiresAt
    }

    public static func make(macID: UUID, deviceID: UUID, now: Date = Date()) -> LockCommand {
        LockCommand(macID: macID, deviceID: deviceID, nonce: randomNonce(),
                    issuedAt: now, expiresAt: now.addingTimeInterval(Challenge.lifetime))
    }
}

/// Phone -> Mac during pairing. Envelope signed by the approval key;
/// `presenceProof` is the presence key's signature over `PairingRequest.proofInput`.
public struct PairingRequest: WireMessage {
    public static let type = MessageType.pairingRequest
    public var macID: UUID
    public var deviceID: UUID
    public var pairingToken: Data
    public var approvalKey: Data   // P256 rawRepresentation
    public var presenceKey: Data
    public var presenceProof: Data
    /// Suggested name shown on the Mac (editable there). Optional so older phones still decode.
    public var deviceName: String?

    public init(macID: UUID, deviceID: UUID, pairingToken: Data, approvalKey: Data, presenceKey: Data, presenceProof: Data,
                deviceName: String? = nil) {
        self.macID = macID; self.deviceID = deviceID; self.pairingToken = pairingToken
        self.approvalKey = approvalKey; self.presenceKey = presenceKey; self.presenceProof = presenceProof
        self.deviceName = deviceName
    }

    static func proofInput(macID: UUID, deviceID: UUID, token: Data, approvalKey: Data) -> Data {
        Data("macunlock-pairing-v1".utf8) + withUnsafeBytes(of: macID.uuid) { Data($0) }
            + withUnsafeBytes(of: deviceID.uuid) { Data($0) } + token + approvalKey
    }
}

/// Mac -> phone after the user confirmed the code and entered the password.
public struct PairingResponse: WireMessage {
    public static let type = MessageType.pairingResponse
    public var macID: UUID
    public var deviceID: UUID
    public var accepted: Bool

    public init(macID: UUID, deviceID: UUID, accepted: Bool) {
        self.macID = macID; self.deviceID = deviceID; self.accepted = accepted
    }
}

/// Phone -> Mac, signed by the presence key: "please send me an unlock challenge" (manual Unlock button).
/// The Mac still demands a Face ID approval, so this alone unlocks nothing.
public struct UnlockRequest: WireMessage {
    public static let type = MessageType.unlockRequest
    public var macID: UUID
    public var deviceID: UUID
    public var nonce: Data
    public var issuedAt: Date
    public var expiresAt: Date

    public init(macID: UUID, deviceID: UUID, nonce: Data, issuedAt: Date, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID
        self.nonce = nonce; self.issuedAt = issuedAt; self.expiresAt = expiresAt
    }

    public static func make(macID: UUID, deviceID: UUID, now: Date = Date()) -> UnlockRequest {
        UnlockRequest(macID: macID, deviceID: deviceID, nonce: randomNonce(),
                      issuedAt: now, expiresAt: now.addingTimeInterval(Challenge.lifetime))
    }
}

/// Shown as a QR code on the Mac during pairing.
public struct PairingQR: Codable, Equatable, Sendable {
    public var macID: UUID
    public var macName: String
    public var macKey: Data      // P256 rawRepresentation
    public var token: Data
    public init(macID: UUID, macName: String, macKey: Data, token: Data) {
        self.macID = macID; self.macName = macName; self.macKey = macKey; self.token = token
    }
    public func encoded() throws -> String { try Codec.encoder.encode(self).base64EncodedString() }
    public static func decode(_ string: String) throws -> PairingQR {
        guard let d = Data(base64Encoded: string), let q = try? Codec.decoder.decode(PairingQR.self, from: d)
        else { throw UnlockError.malformed }
        return q
    }
}

/// Bluetooth identifiers shared by both apps.
public enum BLE {
    public static let serviceUUID = "6E1A0001-5B7C-4C1D-9A3E-0D6F2B8C4A10"
    public static let requestUUID = "6E1A0002-5B7C-4C1D-9A3E-0D6F2B8C4A10"   // Mac -> phone, notify
    public static let responseUUID = "6E1A0003-5B7C-4C1D-9A3E-0D6F2B8C4A10"  // phone -> Mac, write
    /// Garmin watch (D30, D31): its own characteristics in the main service, so it never sees phone traffic.
    public static let watchRxUUID = "6E1A0012-5B7C-4C1D-9A3E-0D6F2B8C4A10"   // Mac -> watch, notify
    public static let watchTxUUID = "6E1A0013-5B7C-4C1D-9A3E-0D6F2B8C4A10"   // watch -> Mac, write
}

/// Mac -> phone. Signed by the Mac identity key. Tells the phone whether the screen is locked, so it shows
/// only the button that applies. Display only: a stale or missing state never unlocks anything.
public struct MacState: WireMessage {
    public static let type = MessageType.macState
    public var macID: UUID
    public var deviceID: UUID
    public var locked: Bool
    public var issuedAt: Date
    public var expiresAt: Date

    public init(macID: UUID, deviceID: UUID, locked: Bool, issuedAt: Date, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID; self.locked = locked
        self.issuedAt = issuedAt; self.expiresAt = expiresAt
    }

    public static func make(macID: UUID, deviceID: UUID, locked: Bool, now: Date = Date()) -> MacState {
        MacState(macID: macID, deviceID: deviceID, locked: locked, issuedAt: now, expiresAt: now.addingTimeInterval(Challenge.lifetime))
    }
}
