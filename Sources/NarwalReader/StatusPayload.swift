import Foundation
import NarwalSupport

// MQTT and the protobuf payload both use little-endian base-128 length prefixes.
// Slices keep parsing bounded by the received packet, even for untrusted lengths.
struct ByteCursor {
    var bytes: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

    mutating func byte() throws -> UInt8 {
        guard let value = bytes.popFirst() else { throw Failure("mqtt", "truncated_packet") }
        return value
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count else { throw Failure("mqtt", "truncated_packet") }
        defer { bytes.removeFirst(count) }
        return bytes.prefix(count)
    }

    mutating func number(limit: Int = 4) throws -> UInt64 {
        var result: UInt64 = 0
        for index in 0..<limit {
            let value = try byte()
            if index == 9 && value > 1 { break }
            result |= UInt64(value & 127) << (index * 7)
            if value < 128 { return result }
        }
        throw Failure("mqtt", "invalid_number")
    }

    mutating func block() throws -> ArraySlice<UInt8> {
        let length = try number()
        return try take(Int(length))
    }

    mutating func binary() throws -> ArraySlice<UInt8> {
        let length = try Int(byte()) * 256 + Int(byte())
        return try take(length)
    }
}

func variableLength(_ value: Int) -> [UInt8] {
    var n = value
    var result: [UInt8] = []
    repeat {
        let low = UInt8(n & 127)
        n >>= 7
        result.append(n > 0 ? low | 128 : low)
    } while n > 0
    return result
}

// Minimal subset of GetDeviceBaseStatusResponse, RobotBaseStatus and RobotTaskStatus.
// Skip unknown fields by their protobuf wire type. Never infer omitted proto3 values.
struct StatusFields {
    var integers = [Int: UInt64]()
    var messages = [Int: ArraySlice<UInt8>]()
    var repeated = [Int: [ArraySlice<UInt8>]]()
    var floats = [Int: Float]()

    init(_ data: ArraySlice<UInt8>, keeping: Set<Int>, framed: Bool = false,
         repeating: Set<Int> = []) throws {
        var cursor = ByteCursor(data)
        if framed && data.first == 1 {
            _ = try cursor.byte()
            _ = try cursor.block() // Narwal response header
        }
        while !cursor.bytes.isEmpty {
            let tag = try cursor.number(limit: 5)
            let field = Int(tag >> 3)
            guard (1...0x1fffffff).contains(field) else { throw Failure("mqtt", "invalid_payload") }
            switch tag & 7 {
            case 0:
                let value = try cursor.number(limit: 10)
                if keeping.contains(field) { integers[field] = value }
            case 1:
                _ = try cursor.take(8)
            case 2:
                let bytes = try cursor.block()
                if repeating.contains(field) { repeated[field, default: []].append(bytes) }
                if keeping.contains(field) { messages[field] = bytes }
            case 5:
                let bytes = try cursor.take(4)
                if keeping.contains(field) {
                    let bits = bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    floats[field] = Float(bitPattern: bits)
                }
            default:
                throw Failure("mqtt", "invalid_payload")
            }
        }
    }

    func code(_ field: Int) -> Int? {
        integers[field].flatMap { $0 <= 255 ? Int($0) : nil }
    }
}

enum StatusPayload {
    private static func baseStatus(_ data: ArraySlice<UInt8>, keeping fields: Set<Int>) throws -> StatusFields {
        let response = try StatusFields(data, keeping: [1, 2, 3], framed: true)
        guard response.integers[1] == 1, (response.integers[3] ?? 0) == 0 else {
            throw Failure("mqtt", "status_request_failed")
        }
        guard let raw = response.messages[2] else { throw Failure("mqtt", "missing_status") }
        return try StatusFields(raw, keeping: fields)
    }

    static func decodeTanks(_ data: ArraySlice<UInt8>, receivedAt: Date) throws -> TankSnapshot {
        // Only the two station tank enums. Field 28 is the robot's own water tank.
        let base = try baseStatus(data, keeping: [23, 24])
        func state(_ field: Int) -> Int32? {
            base.integers[field].flatMap { Int32(exactly: Int64(bitPattern: $0)) }
        }
        return TankSnapshot(fetchedAt: receivedAt, cleanWater: state(23), dirtyWater: state(24))
    }

    static func decodeSupplies(_ data: ArraySlice<UInt8>, receivedAt: Date) throws -> SupplySnapshot {
        // Field 21 is the robot's bag, not the station bag. Field 38 has no verified meaning on Z10.
        let base = try baseStatus(data, keeping: [12, 35, 39, 40, 41])
        return SupplySnapshot(fetchedAt: receivedAt, stationBag: base.code(39),
                              stationBagHealth: base.floats[35], detergent: base.code(12),
                              heavyDetergent: base.code(40), heavyDetergentPercent: base.code(41))
    }

    static func decode(_ data: ArraySlice<UInt8>, receivedAt: Date) throws -> LiveSnapshot {
        let base = try baseStatus(data, keeping: [2, 3, 11, 47])
        let task = try base.messages[3].map { try StatusFields($0, keeping: [1, 2, 3]) }
        let pause = task?.code(2)
        let battery = base.floats[2].flatMap { (0...100).contains($0) ? $0 : nil }
        return LiveSnapshot(fetchedAt: receivedAt, batteryPercent: battery, charging: base.code(47),
                            contact: base.code(11), task: task?.code(1), idle: task?.code(3),
                            paused: pause.flatMap { $0 <= 1 ? $0 == 1 : nil })
    }
}
