import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalStatus

final class SupplyTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 0)

    private func field(_ number: Int, _ value: Int) -> [UInt8] {
        variableLength(number << 3) + variableLength(value)
    }

    private func score(_ value: Float) -> [UInt8] {
        variableLength((35 << 3) | 5) + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
    }

    private func payload(_ base: [UInt8]) -> ArraySlice<UInt8> {
        ([1, 0, 8, 1, 18] + variableLength(base.count) + base)[...]
    }

    private func report(_ base: [UInt8]) throws -> Object {
        let snapshot = try StatusPayload.decodeSupplies(payload(base), receivedAt: time)
        let result = try CLI.supplyReport(JSONEncoder().encode(snapshot))
        let json = try CLI.line(result.json)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
        XCTAssertEqual(result.hasValues, value["status"] as? String != "no_data")
        return value
    }

    func testAbsentHeavyDetergentIgnoresPositivePercentage() throws {
        // Deliberately inconsistent synthetic fields, including an unrelated liquid.
        let base = field(12, 4) + score(72.5) + field(38, 31) + field(39, 1) + field(40, 1) + field(41, 58)
        let value = try report(base)
        let expected: Object = [
            "fetched_at": "1970-01-01T00:00:00Z", "status": "ok",
            "station_dust_bag": ["status": "installed", "health_score": 72.5] as Object,
            "detergent": ["status": "running_low", "remaining_percent": NSNull()] as Object,
            "heavy_duty_detergent": ["status": "not_installed", "remaining_percent": NSNull()] as Object,
            "wood_floor_maintenance_solution": ["status": NSNull(), "remaining_percent": NSNull()]
        ]
        XCTAssertEqual(try CLI.line(value), try CLI.line(expected))
        let live = try StatusPayload.decode(payload(base), receivedAt: time)
        let liveData = try JSONEncoder().encode(live)
        let old = try CLI.liveReport(liveData)
        XCTAssertEqual(old.json.count, 8)
        XCTAssertFalse(old.hasValues)
        XCTAssertThrowsError(try CLI.supplyReport(liveData))
        let supplies = try StatusPayload.decodeSupplies(payload(base), receivedAt: time)
        XCTAssertThrowsError(try CLI.liveReport(JSONEncoder().encode(supplies)))
    }

    func testStationBagStatusIsIndependentOfScoreAndRobotBag() throws {
        for (code, label) in [(1, "installed"), (2, "not_installed"), (3, "replacement_suggested"), (4, "abnormal")] {
            let value = try report(field(21, 3) + field(39, code) + score(63.5))
            let bag = try XCTUnwrap(value["station_dust_bag"] as? Object)
            XCTAssertEqual(bag["status"] as? String, label)
            if code == 1 || code == 3 {
                XCTAssertEqual(bag["health_score"] as? Double, 63.5)
            } else {
                XCTAssertTrue(bag["health_score"] is NSNull)
            }
            XCTAssertEqual(value["status"] as? String, "partial")
        }
        let zero = try report(field(39, 1) + score(0))
        let bag = try XCTUnwrap(zero["station_dust_bag"] as? Object)
        XCTAssertEqual(bag["health_score"] as? Int, 0)
        XCTAssertEqual(bag["status"] as? String, "installed")
        for invalid in [Float.nan, .infinity, -1, 101] {
            let result = try report(field(39, 1) + score(invalid) + field(12, 1) + field(40, 1))
            XCTAssertEqual(result["status"] as? String, "partial")
            XCTAssertTrue((result["station_dust_bag"] as? Object)?["health_score"] is NSNull)
        }
    }

    func testSeparateDetergentCodesAndConsistentReportedPercentOnly() throws {
        let standard = ["installed_not_empty", "not_installed", "empty", "running_low", "not_in_use"]
        for (index, label) in standard.enumerated() {
            let value = try report(field(12, index + 1) + field(41, 63))
            let detergent = try XCTUnwrap(value["detergent"] as? Object)
            XCTAssertEqual(detergent["status"] as? String, label)
            XCTAssertTrue(detergent["remaining_percent"] is NSNull)
        }
        let cases: [(Int, Int?, String, Int?)] = [
            (1, 100, "not_installed", nil), (2, 75, "installed_not_empty", 75),
            (2, 100, "installed_not_empty", 100), (2, 101, "installed_not_empty", nil),
            (2, 0, "installed_not_empty", nil), (3, nil, "empty", nil),
            (3, 0, "empty", 0), (3, 100, "empty", nil), (4, 9, "running_low", 9),
            (4, 100, "running_low", nil)
        ]
        for (code, percent, label, expected) in cases {
            let base = field(12, 1) + field(39, 2) + field(40, code) + (percent.map { field(41, $0) } ?? [])
            let result = try report(base)
            let heavy = try XCTUnwrap(result["heavy_duty_detergent"] as? Object)
            XCTAssertEqual(heavy["status"] as? String, label)
            XCTAssertEqual(heavy["remaining_percent"] as? Int, expected)
            XCTAssertEqual(heavy["remaining_percent"] is NSNull, expected == nil)
            XCTAssertEqual(result["status"] as? String, code == 1 || expected != nil ? "ok" : "partial")
        }
    }

    func testMissingUnknownOrUnrelatedFieldsNeverBecomeSupplyValues() throws {
        let other = field(21, 1) + field(38, 75) + field(41, 100) + score(90)
        for code in [0, 9, 256] {
            let result = try report(other + field(12, code) + field(39, code) + field(40, code))
            XCTAssertEqual(result["status"] as? String, "no_data")
            for key in ["station_dust_bag", "detergent", "heavy_duty_detergent", "wood_floor_maintenance_solution"] {
                let item = try XCTUnwrap(result[key] as? Object)
                XCTAssertTrue(item.values.allSatisfy { $0 is NSNull })
            }
        }
        XCTAssertEqual(try report([])["status"] as? String, "no_data")
        let marker = UUID().uuidString
        let base = [UInt8(106), UInt8(marker.utf8.count)] + marker.utf8 + field(38, 77) + field(12, 1)
        let snapshot = try StatusPayload.decodeSupplies(payload(base), receivedAt: time)
        let wire = try JSONEncoder().encode(snapshot)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? Object)
        XCTAssertEqual(Set(fields.keys), ["kind", "fetchedAt", "detergent"])
        for data in [wire, try CLI.line(CLI.supplyReport(wire).json)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(marker))
        }
    }

    func testRejectsErrorsAndNonLiveOperationsBeforeConnecting() async throws {
        for bytes: [UInt8] in [[], [8, 1], [8, 2, 18, 0], [8, 1, 18, 0, 24, 1], [8, 1, 18, 2, 96]] {
            XCTAssertThrowsError(try StatusPayload.decodeSupplies(bytes[...], receivedAt: time))
        }
        for op: StatusSession.Operation in [.reminders, .dustBinCleaned] {
            let session = try StatusSession(token: "mock", uuid: "owner",
                                            target: ["deviceId": "unit", "productId": "model"], operation: op)
            do {
                _ = try await StatusConnection.fetchSupplies(session)
                XCTFail("Accepted an unrelated operation")
            } catch let error as Failure {
                XCTAssertEqual(error.json["error"] as? String, "unexpected_operation")
            }
        }
    }
}
