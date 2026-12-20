import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalStatus

final class TankTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 0)

    private func field(_ number: Int, _ value: Int) -> [UInt8] {
        variableLength(number << 3) + variableLength(value)
    }

    private func message(_ number: Int, _ bytes: [UInt8]) -> [UInt8] {
        variableLength((number << 3) | 2) + variableLength(bytes.count) + bytes
    }

    private func payload(_ base: [UInt8]) -> ArraySlice<UInt8> {
        ([1, 0, 8, 1] + message(2, base))[...]
    }

    private func report(_ base: [UInt8]) throws -> Object {
        let snapshot = try StatusPayload.decodeTanks(payload(base), receivedAt: time)
        let value = try CLI.tankReport(JSONEncoder().encode(snapshot))
        let json = try CLI.line(value.json)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
        XCTAssertEqual(value.hasValues, result["status"] as? String != "no_data")
        return result
    }

    func testTwoNormalTanksWithEmptyDetailMessages() throws {
        let detail = message(25, message(6, []) + message(5, []))
        let value = try report(field(24, 1) + detail + field(23, 1))
        let expected: Object = [
            "fetched_at": "1970-01-01T00:00:00Z", "status": "ok",
            "clean_water_tank": ["code": 1, "status": "normal"] as Object,
            "dirty_water_tank": ["code": 1, "status": "normal"] as Object
        ]
        XCTAssertEqual(try CLI.line(value), try CLI.line(expected))
    }

    func testCodeTwoNeverDistinguishesFullFromMissingEvenWithDetails() throws {
        let extra = message(25, message(6, field(1, 1) + field(2, 0xABCD)))
        for details in [[], extra, field(14, 2) + field(28, 2)] {
            let value = try report(field(23, 2) + field(24, 2) + details)
            let clean = try XCTUnwrap(value["clean_water_tank"] as? Object)
            let dirty = try XCTUnwrap(value["dirty_water_tank"] as? Object)
            XCTAssertEqual(value["status"] as? String, "ok")
            XCTAssertEqual(clean["status"] as? String, "empty")
            XCTAssertEqual(dirty["status"] as? String, "full_or_not_installed")
            XCTAssertEqual(dirty["code"] as? Int, 2)
            XCTAssertEqual(Set(dirty.keys), ["code", "status"])
        }
    }

    func testEachTankHasItsOwnEnumAndUnrecognizedCodesStayUnknown() throws {
        let both = try report(field(23, 3) + field(24, 3))
        XCTAssertEqual((both["clean_water_tank"] as? Object)?["status"] as? String, "not_installed")
        XCTAssertEqual((both["dirty_water_tank"] as? Object)?["status"] as? String, "abnormal")
        for code in [0, 4, 99, 258] {
            let value = try report(field(23, 4) + field(24, code))
            XCTAssertEqual(value["status"] as? String, "partial")
            XCTAssertEqual((value["clean_water_tank"] as? Object)?["status"] as? String, "abnormal")
            let dirty = try XCTUnwrap(value["dirty_water_tank"] as? Object)
            XCTAssertEqual(dirty["code"] as? Int, code)
            XCTAssertTrue(dirty["status"] is NSNull)
        }
        let dirtyOnly = try report(field(24, 2))
        XCTAssertEqual(dirtyOnly["status"] as? String, "partial")
        XCTAssertTrue((dirtyOnly["clean_water_tank"] as? Object)?["code"] is NSNull)
        XCTAssertEqual((dirtyOnly["dirty_water_tank"] as? Object)?["status"] as? String, "full_or_not_installed")
    }

    func testNoFallbackToWaterSupplyModeRobotTankOrDiagnosticMessages() throws {
        let other = field(14, 1) + field(28, 1) + message(25, message(5, field(1, 1)))
        let wrongWire = message(23, [1]) + message(24, [2])
        for base in [[], other, wrongWire, field(23, Int(UInt32.max) + 2)] {
            let value = try report(base)
            XCTAssertEqual(value["status"] as? String, "no_data")
            for key in ["clean_water_tank", "dirty_water_tank"] {
                let tank = try XCTUnwrap(value[key] as? Object)
                XCTAssertTrue(tank["status"] is NSNull)
                XCTAssertTrue(tank["code"] is NSNull)
            }
        }
        let unknown = try report(field(23, 0) + field(24, 99))
        XCTAssertEqual(unknown["status"] as? String, "no_data")
        XCTAssertEqual((unknown["clean_water_tank"] as? Object)?["code"] as? Int, 0)
    }

    func testMalformedRepliesAndWrongReaderKindsAreRejected() throws {
        for bytes: [UInt8] in [[], [8, 1], [8, 2, 18, 0], [8, 1, 18, 0, 24, 1], [8, 1, 18, 2, 184, 1]] {
            XCTAssertThrowsError(try StatusPayload.decodeTanks(bytes[...], receivedAt: time))
        }
        let marker = UUID().uuidString
        let packet = payload(message(13, Array(marker.utf8)) + field(23, 1) + field(24, 2))
        let wire = try JSONEncoder().encode(StatusPayload.decodeTanks(packet, receivedAt: time))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? Object)
        XCTAssertEqual(Set(fields.keys), ["kind", "fetchedAt", "cleanWater", "dirtyWater"])
        XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains(marker))
        XCTAssertThrowsError(try CLI.supplyReport(wire))
        XCTAssertThrowsError(try CLI.liveReport(wire))
        let live = try StatusPayload.decode(packet, receivedAt: time)
        let liveWire = try JSONEncoder().encode(live)
        XCTAssertThrowsError(try CLI.tankReport(liveWire))
        XCTAssertFalse(try CLI.liveReport(liveWire).hasValues)
    }

    func testOnlyBaseStatusSessionsCanReadTanks() async throws {
        for op: StatusSession.Operation in [.reminders, .dustBinCleaned] {
            let session = try StatusSession(token: "mock", uuid: "owner",
                                            target: ["deviceId": "unit", "productId": "model"], operation: op)
            do {
                _ = try await StatusConnection.fetchTanks(session)
                XCTFail("Accepted a non-status operation")
            } catch let error as Failure {
                XCTAssertEqual(error.json["error"] as? String, "unexpected_operation")
            }
        }
    }
}
