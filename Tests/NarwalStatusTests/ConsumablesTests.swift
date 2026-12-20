import XCTest
import NarwalSupport
@testable import NarwalStatus

private extension Part {
    init(_ item: Object) { self.init(Reading(item)) }
}

final class ConsumablesTests: XCTestCase {
    private func output(_ parts: [Part]) throws -> Object {
        let report = Report(parts: parts, fetchedAt: Date(timeIntervalSince1970: 0))
        let data = try CLI.line(report.json)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func maintenance(_ item: Object) throws -> Object {
        let report = try output([Part(item)])
        let rows = try XCTUnwrap(report["parts"] as? [Object])
        let result = try XCTUnwrap(rows.first?["maintenance"] as? Object)
        XCTAssertTrue(result["reminder_active"] is NSNull)
        return result
    }

    func testReplacementCountersAndBoundary() throws {
        for (type, used, left) in [(3, 61, 0), (2, 60, 0), (5, 59, 1)] {
            let item: Object = ["type": type, "item_type": 2, "progress_bar_switch": 1,
                                "usage_duration": used, "total_duration": 60, "name": "テスト部品"]
            let info = try maintenance(item)
            XCTAssertEqual(info["kind"] as? String, "replacement")
            XCTAssertEqual(info["threshold_reached"] as? Bool, left == 0)
            XCTAssertEqual(info["seconds_until_threshold"] as? Int, left)
            XCTAssertTrue(info["guidance"] is NSNull)
            XCTAssertEqual(Part(item).remaining, left)
        }
    }

    func testCleaningCounterIsSeparateFromLifetimeAndNotification() throws {
        for used in [0, 107999, 108000, 108001] {
            let item: Object = ["type": "104", "itemType": "1", "progressBarSwitch": "0",
                                "name": "Cleaning Tray", "usageDuration": used, "totalDuration": 108000,
                                "subtitle": "  Clean regularly.  "]
            let info = try maintenance(item)
            XCTAssertEqual(info["kind"] as? String, "cleaning")
            XCTAssertEqual(info["guidance"] as? String, "Clean regularly.")
            XCTAssertEqual(info["threshold_reached"] as? Bool, used >= 108000)
            XCTAssertEqual(info["seconds_until_threshold"] as? Int, max(0, 108000 - used))
            let report = try output([Part(item)])
            XCTAssertEqual(report["status"] as? String, "partial")
            let row = try XCTUnwrap((report["parts"] as? [Object])?.first)
            for key in ["remaining_seconds", "remaining_percent", "remaining_hours"] {
                XCTAssertTrue(row[key] is NSNull)
            }
        }
        let changed: Object = ["type": 104, "item_type": 1, "progress_bar_switch": false,
                               "usage_duration": 40, "total_duration": 50]
        XCTAssertEqual(try maintenance(changed)["seconds_until_threshold"] as? Int, 10)
        XCTAssertEqual(try output([Part(changed)])["status"] as? String, "partial")
    }

    func testGuidanceNeverImpliesATimeOrAnActiveReminder() throws {
        for (type, total) in [(8, 115200), (1, 540000), (22, 100), (23, 100), (999, 60)] {
            let item: Object = ["type": type, "item_type": 2, "progress_bar_switch": 0,
                                "usage_duration": total + 1, "total_duration": total,
                                "subtitle": "Replace regularly."]
            let info = try maintenance(item)
            XCTAssertEqual(info["kind"] as? String, "guidance")
            XCTAssertEqual(info["guidance"] as? String, "Replace regularly.")
            XCTAssertTrue(info["threshold_reached"] is NSNull)
            XCTAssertTrue(info["seconds_until_threshold"] is NSNull)
            XCTAssertNil(Part(item).remaining)
        }
        let note: Object = ["name": "センサー", "subtitle": "定期的に拭いてください。"]
        XCTAssertEqual(try maintenance(note)["guidance"] as? String, "定期的に拭いてください。")
        XCTAssertEqual(try output([Part(note)])["status"] as? String, "partial")
    }

    func testMissingOrMismatchedFieldsNeverClassifyByNameOrText() throws {
        let base: Object = ["name": "Cleaning Tray", "type": 104, "item_type": 1,
                            "usage_duration": 100, "total_duration": 50, "subtitle": "Clean now."]
        let variants: [Object] = [[:], ["progress_bar_switch": "invalid"],
                                  ["progress_bar_switch": false, "type": 107],
                                  ["progress_bar_switch": 0, "item_type": 2],
                                  ["progress_bar_switch": 1, "type": 999, "item_type": 2]]
        for variant in variants {
            let info = try maintenance(base.merging(variant) { _, new in new })
            XCTAssertEqual(info["kind"] as? String, "guidance")
            XCTAssertTrue(info["threshold_reached"] is NSNull)
            XCTAssertTrue(info["seconds_until_threshold"] is NSNull)
        }
        for value in ["  ", NSNull(), true, ["unexpected"]] as [Any] {
            let item: Object = ["name": "Cleaning Tray", "subtitle": value]
            let info = try maintenance(item)
            XCTAssertTrue(info["kind"] is NSNull)
            XCTAssertTrue(info["guidance"] is NSNull)
            XCTAssertEqual(try output([Part(item)])["status"] as? String, "no_data")
        }
    }

    func testKnownPartsWithInvalidCountersHaveUnknownTiming() throws {
        for (type, group, progress) in [(104, 1, false), (3, 2, true)] {
            let base: Object = ["type": type, "item_type": group, "progress_bar_switch": progress]
            let variants: [Object] = [["usage_duration": 111000], ["total_duration": 108000],
                                      ["usage_duration": 0, "total_duration": 0],
                                      ["usage_duration": false, "total_duration": 108000]]
            for variant in variants {
                let info = try maintenance(base.merging(variant) { _, new in new })
                XCTAssertEqual(info["kind"] as? String, progress ? "replacement" : "cleaning")
                XCTAssertTrue(info["seconds_until_threshold"] is NSNull)
                XCTAssertTrue(info["threshold_reached"] is NSNull)
            }
        }
    }

    func testSnakeCaseAndReportTime() throws {
        let part = Part(["name": "サイドブラシ", "usage_duration": "900",
                         "total_duration": 3600, "progress_bar_switch": true])
        let report = try output([part])
        XCTAssertEqual(report["status"] as? String, "ok")
        XCTAssertEqual(report["fetched_at"] as? String, "1970-01-01T00:00:00Z")
        let items = try XCTUnwrap(report["parts"] as? [Object])
        let row = try XCTUnwrap(items.first)
        XCTAssertEqual(row["name"] as? String, "サイドブラシ")
        XCTAssertEqual(row["usage_seconds"] as? Int, 900)
        XCTAssertEqual(row["total_seconds"] as? Int, 3600)
        XCTAssertEqual(row["remaining_seconds"] as? Int, 2700)
        XCTAssertEqual(row["remaining_hours"] as? Double, 0.75)
        XCTAssertEqual(row["remaining_percent"] as? Double, 75)
    }

    func testCamelCaseAndRealZero() throws {
        for (used, remaining) in [(0, 100), (99, 1), (100, 0), (101, 0)] {
            let part = Part(["name": "モップ", "usage_duration": NSNull(), "usageDuration": used,
                             "totalDuration": "100", "progressBarSwitch": "1"])
            XCTAssertEqual(part.remaining, remaining)
            XCTAssertEqual(part.json["remaining_percent"] as? Double, Double(remaining))
        }
    }

    func testInvalidDurationsAreNeverZeroFilled() throws {
        let invalid: [Any] = [NSNull(), false, true, -1, 0.5, "1.2", "", "-10",
                              "100000000000000000000", ["unexpected"]]
        for value in invalid {
            let part = Part(["usageDuration": value, "totalDuration": 90, "progressBarSwitch": 1])
            XCTAssertNil(part.used)
            XCTAssertNil(part.remaining)
            XCTAssertNil(Part(["usageDuration": 4, "totalDuration": value,
                               "progressBarSwitch": 1]).remaining)
        }
        XCTAssertNil(Part(["usageDuration": 4, "totalDuration": 0, "progressBarSwitch": 1]).remaining)
    }

    func testMissingAndUntimedRowsStayVisibleWithExplicitNulls() throws {
        let report = try output([
            Part(["name": "フィルター", "usageDuration": 3, "progressBarSwitch": true]),
            Part(["name": "バッグ", "usageDuration": 0, "totalDuration": 100, "progressBarSwitch": false]),
            Part(["usageDuration": 0, "totalDuration": 1]),
            Part([:])
        ])
        XCTAssertEqual(report["status"] as? String, "no_data")
        let rows = try XCTUnwrap(report["parts"] as? [Object])
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.first?["name"] as? String, "フィルター")
        XCTAssertTrue(rows.last?["name"] is NSNull)
        for row in rows {
            for key in ["remaining_seconds", "remaining_percent", "remaining_hours"] {
                XCTAssertTrue(row[key] is NSNull)
            }
        }
        XCTAssertEqual(try output([])["status"] as? String, "no_data")
        let partial = try output([Part(["usageDuration": 0, "totalDuration": 1, "progressBarSwitch": 1]),
                                  Part(["name": "バッグ"])])
        XCTAssertEqual(partial["status"] as? String, "partial")
    }
}
