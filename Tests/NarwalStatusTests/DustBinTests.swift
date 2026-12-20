import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalDustBin

final class DustBinTests: XCTestCase {
    private final class Fixture: DustBinClient {
        var calls = [String]()
        var counts: [Int] = [100, 0]
        var due: [Set<Int>] = [[1, 6, 20], [6, 20]]
        var replacement: [Set<Int>] = [[1, 3], [1, 3]]
        var otherCounts = [800, 800]
        var binName = "Dust Bin"
        var binType = 101
        var duplicate = false
        var idle = true
        var loseReply = false

        func parts() async throws -> Snapshot {
            calls.append("parts")
            guard !counts.isEmpty else { throw Failure("fixture", "rest_failed") }
            let bin = Reading(["name": binName, "type": binType, "item_type": 1,
                               "usage_duration": counts.removeFirst(), "progress_bar_switch": false])
            let filter = Reading(["name": "Dust Bin Filter", "type": 1,
                                  "usage_duration": otherCounts.removeFirst()])
            return Snapshot(parts: duplicate ? [bin, filter, bin] : [bin, filter], fetchedAt: Date(timeIntervalSince1970: 120))
        }

        func reminders() async throws -> DueItems {
            calls.append("reminders")
            guard !due.isEmpty else { throw Failure("fixture", "mqtt_failed") }
            return DueItems(maintenance: due.removeFirst(), replacement: replacement.removeFirst(), fetchedAt: Date(timeIntervalSince1970: 120))
        }

        func isIdle() async throws -> Bool {
            calls.append("idle")
            return idle
        }

        func markDustBinCleaned() async throws {
            calls.append("reset")
            if loseReply { throw Failure("mqtt", "timeout") }
        }
    }

    func testOnlyManualModesAndOneFixedPackedMaintenanceItem() throws {
        for args in [[], ["reset", "all"], ["reset", "1"], ["reset", "--force"], ["setup"], ["live"]] {
            XCTAssertThrowsError(try DustBin.Mode(args))
        }
        for operation in [StatusSession.Operation.reminders, .dustBinCleaned] {
            let session = try StatusSession(token: "fake", uuid: "u",
                                            target: ["productId": "p", "deviceId": "d"], operation: operation)
            let topic = "/p/d/consumable/" + (operation == .reminders ? "get_consumable_info" : "reset_consumable_info")
            XCTAssertEqual(session.reply, topic + "/response")
            var exchange = StatusExchange(session)
            _ = try exchange.receive(0x20, [0, 0, 0])
            guard case .send(let packet) = try exchange.receive(0x90, [0, 1, 0, 0]) else { return XCTFail() }
            var cursor = ByteCursor(packet[...])
            XCTAssertEqual(try cursor.byte(), 0x30)
            var request = ByteCursor(try cursor.block())
            XCTAssertTrue(cursor.bytes.isEmpty)
            XCTAssertEqual(String(decoding: try request.binary(), as: UTF8.self), topic)
            _ = try request.block()
            XCTAssertEqual(try request.byte(), 1)
            XCTAssertEqual(try request.block(), [10, 1, 117, 18, 1, 117])
            if operation == .reminders {
                XCTAssertTrue(request.bytes.isEmpty)
            } else {
                // Only field 1 (maintenance), packed [DUST_BOX]. No replacement field.
                XCTAssertEqual(request.bytes, [10, 3, 10, 1, 1])
            }
            XCTAssertThrowsError(try exchange.receive(0x90, [0, 1, 0, 0]))
        }
    }

    func testDecodeDistinctListsAndRejectMissingMalformedOrFailedReply() throws {
        func parse(_ payload: [UInt8]) throws -> DueItems {
            try DueItems.decode(.init(payload: payload[...], receivedAt: Date(timeIntervalSince1970: 180)))
        }
        let packed = try parse([1, 0, 10, 9, 10, 3, 1, 2, 20, 18, 2, 1, 3])
        XCTAssertEqual(packed.maintenance, [1, 2, 20])
        XCTAssertEqual(packed.replacement, [1, 3])
        let single = try parse([10, 4, 8, 20, 16, 1, 16, 0])
        XCTAssertFalse(single.maintenance.contains(1))
        XCTAssertTrue(single.replacement.contains(1))
        XCTAssertTrue(try parse([10, 0]).maintenance.isEmpty)
        for bad: [UInt8] in [[], [1, 0], [16, 0], [10, 0, 16, 2], [10, 3, 10, 2, 1],
                             [10, 2, 8, 0], [10, 0, 10, 0], [10, 2, 24, 1]] {
            XCTAssertThrowsError(try parse(bad))
        }
    }

    func testReadOnlyAndNonIdleNeverReset() async throws {
        let check = Fixture()
        _ = try await DustBin(device: check).run(.check)
        XCTAssertEqual(check.calls, ["parts", "reminders"])
        let active = Fixture()
        active.idle = false
        let result = try await DustBin(device: active).run(.reset) {}
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertEqual(active.calls, ["parts", "reminders", "idle"])
    }

    func testNoWriteOnWrongOrAmbiguousPartOrUnavailableReminders() async throws {
        for i in 0..<5 {
            let device = Fixture()
            switch i {
            case 0: device.binName = "Dust Bin Filter"
            case 1: device.binType = 8
            case 2: device.duplicate = true
            case 3: device.due = []
            default: device.counts = []
            }
            do {
                _ = try await DustBin(device: device).run(.reset) {}
                XCTFail("Unconfirmed target")
            } catch is Failure {}
            XCTAssertFalse(device.calls.contains("reset"))
        }
    }

    func testVerifyBothEffectsEvenIfReplyIsLostWithoutRetry() async throws {
        let device = Fixture()
        device.loseReply = true
        let result = try await DustBin(device: device).run(.reset) {}
        XCTAssertEqual(device.calls, ["parts", "reminders", "idle", "reset", "reminders", "parts"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.json["matched_response"] as? Bool, false)
        XCTAssertEqual(result.json["reminder_cleared"] as? Bool, true)
        XCTAssertEqual(result.json["counter_reset"] as? Bool, true)
    }

    func testAlreadyZeroAndNoDueNeverCountAsVerified() async throws {
        let device = Fixture()
        device.due = [[20], [20]]
        device.counts = [0, 0]
        let result = try await DustBin(device: device).run(.reset) {}
        let wire = try JSONSerialization.data(withJSONObject: result.json)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? Object)
        XCTAssertEqual(value["matched_response"] as? Bool, true)
        XCTAssertTrue(value["counter_reset"] is NSNull)
        XCTAssertTrue(value["reminder_cleared"] is NSNull)
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertEqual(device.calls.filter { $0 == "reset" }.count, 1)
    }

    func testPartialReadbacksAndOtherChanges() async throws {
        for i in 0..<5 {
            let device = Fixture()
            switch i {
            case 0: device.counts = [100, 99]
            case 1: device.counts = [100]
            case 2: device.due = [[1]]
            case 3: device.replacement = [[3], []]
            default: device.otherCounts = [800, 0]
            }
            let result = try await DustBin(device: device).run(.reset) {}
            XCTAssertEqual(result.exitCode, 2)
            XCTAssertEqual(result.json["outcome"] as? String,
                           ["partially_verified", "readback_incomplete", "readback_incomplete",
                            "other_changes_observed", "other_changes_observed"][i])
            XCTAssertEqual(device.calls.filter { $0 == "reset" }.count, 1)
        }
    }
}
