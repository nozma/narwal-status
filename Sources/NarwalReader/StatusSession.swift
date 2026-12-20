import Foundation
import NarwalSupport

// All outbound application topics and payloads are fixed here. No generic publish
// interface, wildcards, persistent session, will or retained request.
struct StatusSession {
    enum Operation: Equatable {
        case live, reminders, dustBinCleaned
        case replaced(ReplacementPart)
        case motion(RobotMotion)

        var topic: String {
            switch self {
            case .live: return "status/get_device_base_status"
            case .reminders: return "consumable/get_consumable_info"
            case .dustBinCleaned, .replaced: return "consumable/reset_consumable_info"
            case .motion(let motion): return motion.topic
            }
        }
    }

    static let host = "us-01.mqtt.narwaltech.com"
    let operation: Operation
    private let account: String
    private let token: String
    private let topic: String
    var reply: String { topic + "/response" }
    let correlation: [UInt8]

    init(token: String, uuid: String?, target: [String: String], operation: Operation = .live) throws {
        guard !token.isEmpty, token.utf8.count <= 65535,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("login", "invalid_token")
        }
        let id = uuid?.isEmpty == false ? uuid : Self.tokenUUID(token)
        guard let id, Self.validID(id) else { throw Failure("login", "missing_account") }
        guard let product = target["productId"], Self.validID(product),
              let device = target["deviceId"], Self.validID(device)
        else { throw Failure("devices", "invalid_id") }
        account = id
        self.token = token
        self.operation = operation
        topic = "/" + product + "/" + device + "/" + operation.topic
        let requestID = Self.stringField(1, UUID().uuidString.lowercased())
        let timestamp = variableLength(Int(Date().timeIntervalSince1970 * 1000))
        correlation = requestID + [24, 0, 32] + timestamp
    }

    private static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                $0 == 45 || $0 == 46 || $0 == 95
        }
    }

    // Some login replies put the UUID only in the token. The broker still authenticates the token.
    private static func tokenUUID(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body),
              let fields = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
        return fields["uuid"] as? String
    }

    private static func stringField(_ field: UInt8, _ string: String) -> [UInt8] {
        [field << 3 | 2] + variableLength(string.utf8.count) + string.utf8
    }

    // Lengths are bounded by the ID and token checks above.
    private func binary(_ bytes: [UInt8]) -> [UInt8] {
        [UInt8(bytes.count >> 8), UInt8(bytes.count & 255)] + bytes
    }

    private func packet(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
        [type] + variableLength(body.count) + body
    }

    func connect() -> [UInt8] {
        let client = "app_" + account + "_" + UUID().uuidString.lowercased()
        var body: [UInt8] = [0, 4, 77, 81, 84, 84, 5, 0xc2, 0, 45, 0] // MQTT 5, clean start
        body += binary(Array(client.utf8))
        body += binary(Array(account.utf8))
        body += binary(Array(token.utf8))
        return packet(0x10, body)
    }

    func subscribe() -> [UInt8] {
        // Packet ID 1, no properties, QoS 0, don't send retained messages.
        packet(0x82, [0, 1, 0] + binary(Array(reply.utf8)) + [0x20])
    }

    func request() -> [UInt8] {
        var properties: [UInt8] = [8] // MQTT 5 Response Topic and Correlation Data
        properties += binary(Array(reply.utf8))
        properties += [9] + binary(correlation)
        // MQTT 5 Message Expiry Interval for time-sensitive writes.
        switch operation {
        case .motion, .replaced: properties += [2, 0, 0, 0, 5]
        default: break
        }
        let auth = Self.stringField(1, account) + Self.stringField(2, account)
        var body = binary(Array(topic.utf8))
        body += variableLength(properties.count) + properties
        body += [1] + variableLength(auth.count) + auth
        switch operation {
        case .motion(let motion):
            body += motion.payload
        case .replaced(let part):
            // consumableInfo (1), packed replaceItems (2), one allowlisted enum.
            body += [0x0a, 0x03, 0x12, 0x01, part.replacementCode]
        case .dustBinCleaned:
            // ResetConsumableInfo_Request.consumableInfo (1), packed maintainItems (1),
            // DUST_BOX (1) only. replaceItems (2) would refer to a different part.
            body += [0x0a, 0x03, 0x0a, 0x01, 0x01]
        case .live, .reminders: break
        }
        return packet(0x30, body) // QoS 0, retain off
    }
}
