import Foundation
import NarwalSupport

// GetConsumableInfo_Response contains independent repeated enum fields. Preserve
// the original order and repetitions, including codes not yet observed on Z10.
enum ReminderPayload {
    private static func code(_ cursor: inout ByteCursor) throws -> Int32 {
        // Protobuf enum values are signed int32. Negative values use a
        // sign-extended varint. Never truncate a large value into a known code.
        let start = cursor.bytes.count
        let raw = try cursor.number(limit: 10)
        guard let value = Int32(exactly: Int64(bitPattern: raw)),
              value < 0 || start - cursor.bytes.count <= 5 else {
            throw Failure("reminders", "invalid_code")
        }
        return value
    }

    static func decode(_ reply: StatusExchange.Reply) throws -> ReminderSnapshot {
        var cursor = ByteCursor(reply.payload)
        if cursor.bytes.first == 1 {
            _ = try cursor.byte()
            _ = try cursor.block()
        }
        var info: ArraySlice<UInt8>?
        while !cursor.bytes.isEmpty {
            switch try cursor.number() {
            case 10 where info == nil: info = try cursor.block()
            case 16:
                guard try cursor.number(limit: 5) == 0 else { throw Failure("reminders", "device_error") }
            default: throw Failure("reminders", "unexpected_response")
            }
        }
        guard let info else { throw Failure("reminders", "missing_info") }
        var fields = ByteCursor(info)
        var cleaning = [Int32](), replacement = [Int32]()
        while !fields.bytes.isEmpty {
            let tag = try fields.number()
            switch tag {
            case 10, 18: // packed enum values
                var items = ByteCursor(try fields.block())
                while !items.bytes.isEmpty {
                    if tag == 10 { cleaning.append(try code(&items)) }
                    else { replacement.append(try code(&items)) }
                }
            case 8: cleaning.append(try code(&fields))
            case 16: replacement.append(try code(&fields))
            default: throw Failure("reminders", "unexpected_item_field")
            }
        }
        return ReminderSnapshot(fetchedAt: reply.receivedAt, cleaning: cleaning, replacement: replacement)
    }
}
