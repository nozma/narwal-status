import Foundation
import NarwalSupport

struct MQTTPackets {
    private var buffer: [UInt8] = []

    mutating func append(_ bytes: Data) {
        buffer.append(contentsOf: bytes)
    }

    // TCP can split even the length prefix or deliver several packets in one read.
    mutating func next() throws -> (UInt8, ArraySlice<UInt8>)? {
        guard buffer.count >= 2 else { return nil }
        var cursor = ByteCursor(buffer[...])
        let type = try cursor.byte()
        let prefix = cursor.bytes.prefix(4)
        if prefix.count < 4 && prefix.allSatisfy({ $0 >= 128 }) { return nil }
        let count = Int(try cursor.number())
        guard count <= 131072 else { throw Failure("mqtt", "packet_too_large") }
        guard cursor.bytes.count >= count else { return nil }
        let body = try cursor.take(count)
        buffer = Array(cursor.bytes)
        return (type, body)
    }
}

struct StatusExchange {
    struct Reply {
        let payload: ArraySlice<UInt8>
        let receivedAt: Date
    }

    enum Step {
        case send([UInt8])
        case ignore
        case received(Reply)
    }

    private enum Phase { case connecting, subscribing, awaitingReply, finished }
    private var phase = Phase.connecting
    private let session: StatusSession
    var connected: Bool { phase != .connecting }

    init(_ session: StatusSession) { self.session = session }

    mutating func receive(_ type: UInt8, _ body: ArraySlice<UInt8>, now: Date = Date()) throws -> Step {
        var cursor = ByteCursor(body)
        switch (phase, type) {
        case (.connecting, 0x20): // CONNACK
            guard try cursor.byte() == 0, try cursor.byte() == 0 else {
                throw Failure("mqtt", "connection_refused")
            }
            _ = try cursor.block()
            guard cursor.bytes.isEmpty else { throw Failure("mqtt", "invalid_connack") }
            phase = .subscribing
            return .send(session.subscribe())

        case (.subscribing, 0x90): // SUBACK, one topic, QoS 0
            guard try cursor.take(2) == [0, 1] else { throw Failure("mqtt", "invalid_suback") }
            _ = try cursor.block()
            guard cursor.bytes == [0] else { throw Failure("mqtt", "subscription_refused") }
            phase = .awaitingReply
            return .send(session.request())

        case (.subscribing, 0x30...0x31), (.awaitingReply, 0x31):
            // Ignore unsolicited messages before the request, and retained messages.
            return .ignore
        case (.awaitingReply, 0x30):
            guard try cursor.binary().elementsEqual(session.reply.utf8),
                  try Self.correlation(cursor.block()) == session.correlation[...] else { return .ignore }
            phase = .finished
            return .received(Reply(payload: cursor.bytes, receivedAt: now))

        case (_, 0xe0):
            throw Failure("mqtt", "broker_disconnected")
        default:
            throw Failure("mqtt", "unexpected_packet")
        }
    }

    private static func correlation(_ properties: ArraySlice<UInt8>) throws -> ArraySlice<UInt8>? {
        var cursor = ByteCursor(properties)
        var id: ArraySlice<UInt8>?
        while !cursor.bytes.isEmpty {
            switch try cursor.number() {
            case 0x09:
                guard id == nil else { throw Failure("mqtt", "duplicate_correlation") }
                id = try cursor.binary()
            case 0x01: _ = try cursor.byte()
            case 0x02: _ = try cursor.take(4)
            case 0x03, 0x08: _ = try cursor.binary()
            case 0x0b: _ = try cursor.number()
            case 0x23: _ = try cursor.take(2)
            case 0x26:
                _ = try cursor.binary()
                _ = try cursor.binary()
            default: throw Failure("mqtt", "invalid_properties")
            }
        }
        return id
    }
}
