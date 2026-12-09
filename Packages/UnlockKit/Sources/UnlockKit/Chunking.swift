import Foundation

/// Splits a message into BLE-sized frames: 4-byte header (messageID u16 BE, index u8, count u8) + body.
public enum Chunker {
    public static let headerSize = 4

    public static func split(_ data: Data, messageID: UInt16, mtu: Int) throws -> [Data] {
        let body = mtu - headerSize
        guard body > 0 else { throw UnlockError.chunkError }
        let count = max(1, (data.count + body - 1) / body)
        guard count <= 255 else { throw UnlockError.chunkError }
        return (0..<count).map { i in
            let slice = data.dropFirst(i * body).prefix(body)
            return Data([UInt8(messageID >> 8), UInt8(messageID & 0xff), UInt8(i), UInt8(count)]) + slice
        }
    }
}

public struct Reassembler: Sendable {
    private struct Partial { var count: Int; var parts: [Int: Data] }
    private var partials: [UInt16: Partial] = [:]
    private var order: [UInt16] = []
    public static let maxInFlight = 8
    public init() {}

    /// Returns the full message once every frame has arrived, otherwise nil.
    public mutating func add(_ frame: Data) throws -> Data? {
        let f = Data(frame)   // re-base indices
        guard f.count >= Chunker.headerSize else { throw UnlockError.chunkError }
        let id = UInt16(f[0]) << 8 | UInt16(f[1]), index = Int(f[2]), count = Int(f[3])
        guard count > 0, index < count else { throw UnlockError.chunkError }
        var p = partials[id] ?? Partial(count: count, parts: [:])
        guard p.count == count else { partials[id] = nil; throw UnlockError.chunkError }
        if partials[id] == nil {
            order.append(id)
            if order.count > Self.maxInFlight { partials[order.removeFirst()] = nil }
        }
        p.parts[index] = f.dropFirst(Chunker.headerSize)
        if p.parts.count == count {
            partials[id] = nil; order.removeAll { $0 == id }
            return (0..<count).reduce(into: Data()) { $0 += p.parts[$1]! }
        }
        partials[id] = p
        return nil
    }
}
