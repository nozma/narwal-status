import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalControl

final class ReplacementTests: XCTestCase {
    private final class Fixture: RemoteReplacementClient {
        var robot = "fixture"
        func replacementBinding(_ request: UUID) throws -> Data { Data((robot + request.uuidString).utf8) }
        var calls = [String]()
        var writes = [ReplacementPart]()
        var rows: [Object] = [
            ["name": "Anti-tangle side brush", "type": 3, "item_type": 2, "usage_duration": 3610,
             "total_duration": 3600, "progress_bar_switch": 1, "reset_btn_switch": 1],
            ["name": "Zero-tangling floating brush", "type": 5, "item_type": 2, "usage_duration": 8500,
             "total_duration": 18000, "progress_bar_switch": 1, "reset_btn_switch": 1],
            ["name": "Silver Ion Mop", "type": 2, "item_type": 2, "usage_duration": 200,
             "total_duration": 3600, "progress_bar_switch": 1, "reset_btn_switch": 1],
            ["name": "Cleaning Tray", "type": 104, "item_type": 1, "usage_duration": 999],
            ["name": "Dust Bin", "type": 101, "item_type": 1]
        ]
        var cleaning: [Int32] = [3, 5, 2]
        var replacement: [Int32] = [3, 98, 98]
        var task: Int? = 1
        var contact: Int? = 2
        var paused: Bool?
        var fault = false, busy = false
        var loseReply = false, failREST = false, failMQTT = false, failStatus = false
        var onSend: (Fixture) -> Void = { _ in }

        func parts() async throws -> Snapshot {
            calls.append("parts")
            if failREST { throw Failure("fixture", "rest") }
            return Snapshot(parts: rows.map(Reading.init), fetchedAt: Date(timeIntervalSince1970: 120))
        }

        func replacementReminders() async throws -> ReminderSnapshot {
            calls.append("reminders")
            if failMQTT { throw Failure("fixture", "mqtt") }
            return ReminderSnapshot(fetchedAt: Date(timeIntervalSince1970: 120), cleaning: cleaning, replacement: replacement)
        }

        func current() async throws -> ControlState {
            calls.append("status")
            if failStatus { throw Failure("fixture", "status") }
            let live = LiveSnapshot(fetchedAt: Date(timeIntervalSince1970: 120), batteryPercent: 68, charging: 1, contact: contact,
                                    task: task, idle: 6, paused: paused)
            return ControlState(live: live, fault: fault, busy: busy)
        }

        func markReplaced(_ part: ReplacementPart) async throws {
            calls.append("send")
            writes.append(part)
            onSend(self)
            if loseReply { throw Failure("fixture", "timeout") }
        }

        func run(_ mode: String = "reset", _ target: String = "side-brush",
                 confirm: (ReplacementPart, Int) -> String? = { part, _ in "reset " + part.rawValue })
            async throws -> Replacement.Result {
            let request = try ReplacementRequest([mode, target])
            let result = try await Replacement(client: self).run(request, confirm: confirm, wait: { self.calls.append("wait") })
            XCTAssertTrue(JSONSerialization.isValidJSONObject(result.json))
            return result
        }
    }

    private func json(_ result: Replacement.Result) throws -> Object {
        let bytes = try JSONSerialization.data(withJSONObject: result.json)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? Object)
    }

    func testOnlyOneNamedTargetAndOnePackedReplacementItem() throws {
        for args in [[], ["reset"], ["preview", "all"], ["reset", "3"], ["reset", "dust-bin"],
                     ["reset", "mop", "side-brush"], ["reset", "mop", "--yes"], ["start", "main-brush"]] {
            XCTAssertThrowsError(try ReplacementRequest(args))
        }
        let examples: [(String, UInt8)] = [("side-brush", 3), ("main-brush", 5), ("mop", 2)]
        XCTAssertEqual(ReplacementPart.allCases.count, examples.count)
        for (name, code) in examples {
            let part = try ReplacementRequest(["reset", name]).part
            let session = try StatusSession(token: "fake", uuid: "u", target: ["productId": "p", "deviceId": "d"],
                                            operation: .replaced(part))
            var packet = ByteCursor(session.request()[...])
            XCTAssertEqual(try packet.byte(), 0x30) // QoS 0, retain off
            var request = ByteCursor(try packet.block())
            XCTAssertTrue(packet.bytes.isEmpty)
            XCTAssertEqual(String(decoding: try request.binary(), as: UTF8.self), "/p/d/consumable/reset_consumable_info")
            XCTAssertEqual(try request.block().suffix(5), [2, 0, 0, 0, 5])
            XCTAssertEqual(try request.byte(), 1)
            _ = try request.block()
            XCTAssertEqual(request.bytes, [10, 3, 18, 1, code]) // packed field 2, no maintainItems
        }
    }

    func testPreviewNeverConfirmsOrWritesAndOnlyShowsTarget() async throws {
        for (i, name) in ["side-brush", "main-brush", "mop"].enumerated() {
            let device = Fixture()
            let result = try await device.run("preview", name) { _, _ in XCTFail(); return nil }
            let report = try json(result)
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertEqual(report["outcome"] as? String, "preview")
            XCTAssertEqual(report["reset_attempted"] as? Bool, false)
            XCTAssertEqual(report["eligible"] as? Bool, true)
            XCTAssertTrue(report["block_reason"] is NSNull)
            XCTAssertEqual(report["name"] as? String, device.rows[i]["name"] as? String)
            XCTAssertEqual(report["replacement_code_basis"] as? String, i == 0 ? "z10_reminder" : "reference_only")
            let before = try XCTUnwrap(report["before"] as? Object)
            XCTAssertEqual(before["usage_seconds"] as? Int, [3610, 8500, 200][i])
            XCTAssertEqual(before["replacement_code_present"] as? Bool, i == 0)
            XCTAssertEqual(before["checked_parts"] as? Int, 5)
            XCTAssertNil(report["after"])
            XCTAssertEqual(device.calls, ["parts", "reminders", "status"])
        }
    }

    func testButtonIsLocalToManualProgram() throws {
        let value = Reading(["resetBtnSwitch": true])
        XCTAssertEqual(value.resetButton, true)
        let bytes = try JSONEncoder().encode(value)
        XCTAssertNil(try JSONDecoder().decode(Reading.self, from: bytes).resetButton)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("reset"))
    }

    func testMissingOrAmbiguousBaselineNeverWrites() async throws {
        let changes: [(Fixture) -> Void] = [
            { $0.rows[0]["name"] = "Silver Ion Mop" }, { $0.rows[0]["type"] = 5 },
            { $0.rows[0]["item_type"] = 1 }, { $0.rows[0]["progress_bar_switch"] = 0 },
            { $0.rows[0]["usage_duration"] = false }, { $0.rows[0]["total_duration"] = 0 },
            { $0.rows.append($0.rows[0]) }, { $0.rows[4]["name"] = "Anti-tangle side brush" },
            { $0.rows.append($0.rows[3]) }, { $0.rows.remove(at: 1) }, { $0.rows[2]["usage_duration"] = nil },
            { $0.failREST = true }, { $0.failMQTT = true }, { $0.failStatus = true }
        ]
        for change in changes {
            let device = Fixture()
            change(device)
            do {
                _ = try await device.run()
                XCTFail("Missing or invalid precondition")
            } catch is Failure {}
            XCTAssertTrue(device.writes.isEmpty)
        }
    }

    func testBlockedConditionsAreVisibleInPreviewAndStopBeforePrompt() async throws {
        let changes: [(Fixture) -> Void] = [
            { $0.rows[0]["reset_btn_switch"] = nil }, { $0.rows[0]["reset_btn_switch"] = 0 },
            { $0.rows[0]["reset_btn_switch"] = 9 }, { $0.rows[0]["usage_duration"] = 0 },
            { $0.task = 2 }, { $0.task = nil }, { $0.paused = true }, { $0.contact = 1 },
            { $0.contact = nil }, { $0.fault = true }, { $0.busy = true }
        ]
        for change in changes {
            let device = Fixture()
            change(device)
            let preview = try await device.run("preview")
            XCTAssertEqual(preview.exitCode, 0)
            XCTAssertEqual(preview.json["eligible"] as? Bool, false)
            XCTAssertNotNil(preview.json["block_reason"] as? String)
            let result = try await device.run { _, _ in XCTFail(); return nil }
            XCTAssertEqual(result.exitCode, 1)
            XCTAssertEqual(result.json["outcome"] as? String, "blocked")
            XCTAssertTrue(device.writes.isEmpty)
        }
    }

    func testWrongPartCancellationAndStateChangesNeverSend() async throws {
        for answer: String? in [nil, "", "yes", "reset mop", "reset side-brush "] {
            let device = Fixture()
            let result = try await device.run { part, used in
                XCTAssertEqual(part, .sideBrush)
                XCTAssertEqual(used, 3610)
                return answer
            }
            XCTAssertEqual(result.json["outcome"] as? String, "cancelled")
            XCTAssertEqual(device.calls, ["parts", "reminders", "status"])
        }
        let changes: [(Fixture) -> Void] = [
            { $0.rows[0]["usage_duration"] = 42 }, { $0.rows[0]["total_duration"] = 888888 },
            { $0.rows[0]["reset_btn_switch"] = 0 }, { $0.rows[1]["usage_duration"] = 0 },
            { $0.replacement.removeLast() }, { $0.cleaning = [] }, { $0.task = 2 }
        ]
        for change in changes {
            let device = Fixture()
            let result = try await device.run { _, _ in change(device); return "reset side-brush" }
            XCTAssertEqual(result.json["outcome"] as? String, "blocked")
            XCTAssertEqual(result.json["reset_attempted"] as? Bool, false)
            XCTAssertTrue(device.writes.isEmpty)
        }
        let device = Fixture()
        do {
            _ = try await device.run { _, _ in device.failMQTT = true; return "reset side-brush" }
            XCTFail("Read failed after confirmation")
        } catch is Failure {}
        XCTAssertTrue(device.writes.isEmpty)
    }

    func testEachReplacementRechecksThenSendsOnceAndVerifiesIndependently() async throws {
        for (i, part) in ReplacementPart.allCases.enumerated() {
            let device = Fixture()
            device.replacement = [3, 5, 2, 98, 98]
            device.onSend = {
                $0.rows[i]["usage_duration"] = 0
                $0.replacement.remove(at: i)
                $0.rows.reverse()
                $0.replacement.reverse()
                $0.cleaning.reverse()
            }
            let result = try await device.run("reset", part.rawValue)
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertEqual(result.json["outcome"] as? String, "verified")
            XCTAssertEqual(result.json["reminder_cleared"] as? Bool, true)
            XCTAssertEqual(result.json["counter_reset"] as? Bool, true)
            XCTAssertEqual(result.json["other_counters_changed"] as? Bool, false)
            XCTAssertEqual(result.json["other_reminders_changed"] as? Bool, false)
            XCTAssertEqual(device.writes, [part])
            XCTAssertEqual(device.calls, ["parts", "reminders", "status", "parts", "reminders", "status",
                                          "send", "wait", "reminders", "parts"])
        }
    }

    func testEarlyReplacementDoesNotClaimReminderWasCleared() async throws {
        let device = Fixture()
        device.onSend = { $0.rows[2]["usage_duration"] = 0 }
        let result = try await device.run("reset", "mop")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(try json(result)["reminder_cleared"] is NSNull)
        XCTAssertEqual(device.writes, [.mop])
    }

    func testNeitherReceiptAloneNorLostResponseCountsAsSuccessOrRetries() async throws {
        let device = Fixture()
        let receipt = try await device.run()
        XCTAssertEqual(receipt.exitCode, 2)
        XCTAssertEqual(receipt.json["outcome"] as? String, "unverified")
        XCTAssertEqual(receipt.json["matched_response"] as? Bool, true)
        XCTAssertEqual(device.writes, [.sideBrush])
        let lost = Fixture()
        lost.loseReply = true
        lost.onSend = { $0.rows[0]["usage_duration"] = 0; $0.replacement.removeFirst() }
        let result = try await lost.run()
        XCTAssertEqual(result.exitCode, 2)
        XCTAssertEqual(result.json["matched_response"] as? Bool, false)
        XCTAssertEqual(result.json["counter_reset"] as? Bool, true)
        XCTAssertEqual(result.json["reminder_cleared"] as? Bool, true)
        XCTAssertEqual(lost.writes, [.sideBrush])
    }

    func testPartialEffectsMissingReadsAndOtherChanges() async throws {
        let cases: [(String, (Fixture) -> Void)] = [
            ("partially_verified", { $0.rows[0]["usage_duration"] = 1 }),
            ("partially_verified", { $0.replacement.append(3) }),
            ("readback_incomplete", { $0.failREST = true }),
            ("readback_incomplete", { $0.rows[0]["usage_duration"] = nil }),
            ("readback_incomplete", { $0.rows[0]["total_duration"] = 777777 }),
            ("readback_incomplete", { $0.failMQTT = true }),
            ("other_changes_observed", { $0.rows[1]["usage_duration"] = 0 }),
            ("other_changes_observed", { $0.rows[4]["usage_duration"] = 0 }),
            ("other_changes_observed", { $0.cleaning.removeFirst() }),
            ("other_changes_observed", { $0.replacement.removeLast() })
        ]
        for (expected, change) in cases {
            let device = Fixture()
            device.onSend = {
                $0.rows[0]["usage_duration"] = 0
                $0.replacement.removeFirst()
                change($0)
            }
            let result = try await device.run()
            let report = try json(result)
            XCTAssertEqual(result.exitCode, 2)
            XCTAssertEqual(report["outcome"] as? String, expected)
            if expected == "readback_incomplete" {
                XCTAssertTrue(report[device.failMQTT ? "reminder_cleared" : "counter_reset"] is NSNull)
                XCTAssertEqual(report[device.failMQTT ? "counter_reset" : "reminder_cleared"] as? Bool, true)
            }
            XCTAssertEqual(device.writes, [.sideBrush])
        }
    }

    func testConcurrentResetIsRefusedUntilFirstReleasesLock() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fd = try Replacement.acquireLock(home: home)
        XCTAssertThrowsError(try Replacement.acquireLock(home: home)) { error in
            XCTAssertEqual((error as? Failure)?.json["error"] as? String, "busy")
        }
        close(fd)
        close(try Replacement.acquireLock(home: home))
    }

    private var home: URL!

    override func setUp() {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func preview(_ bot: Fixture, _ part: String = "side-brush") async throws -> String {
        let request = try RemoteReplacement(["replace-preview", part])
        let result = try await request.run(home: home, open: { bot })
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.json["outcome"] as? String, "preview")
        XCTAssertEqual(result.json["reset_attempted"] as? Bool, false)
        XCTAssertNotNil(result.json["expires_at"] as? String)
        return try XCTUnwrap(result.json["preview_id"] as? String)
    }

    func testRemoteRequiresSpecificPartAndPreviewIDOnlyForReset() throws {
        let id = UUID().uuidString
        for args in [[], ["replace-reset"], ["reset", "mop", id], ["replace-reset", "mop"],
                     ["replace-reset", "all", id], ["replace-reset", "2", id], ["replace-reset", "mop", "yes"],
                     ["replace-reset", "mop", id, "main-brush"], ["replace-preview", "mop", id],
                     ["replace-preview", "dust-bin"], ["replace-preview", "main-brush", "--force"]] {
            XCTAssertThrowsError(try RemoteReplacement(args))
        }
    }

    func testRemotePreviewsThenSingleUseResetForEachPart() async throws {
        for (index, part) in ReplacementPart.allCases.enumerated() {
            let device = Fixture()
            device.replacement = [3, 5, 2, 98]
            let id = try await preview(device, part.rawValue)
            XCTAssertTrue(device.writes.isEmpty)
            XCTAssertEqual(device.calls, ["parts", "reminders", "status"])
            let request = try RemoteReplacement(["replace-reset", part.rawValue, id.uppercased()])
            device.cleaning.reverse()
            device.onSend = {
                $0.rows[index]["usage_duration"] = 0
                $0.replacement.remove(at: index)
            }
            let result = try await request.run(home: home, open: { device }, wait: {})
            XCTAssertEqual(result.code, 0)
            XCTAssertEqual(result.json["outcome"] as? String, "verified")
            XCTAssertNil(result.json["preview_id"])
            XCTAssertEqual(device.calls, ["parts", "reminders", "status", "parts", "reminders",
                                          "status", "send", "reminders", "parts"])
            do {
                _ = try await request.run(home: home, open: { XCTFail("replayed"); return device })
                XCTFail("Duplicate")
            } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, "duplicate_request") }
            XCTAssertEqual(device.writes, [part])
        }
    }

    func testRemoteNoTicketIfBlockedAndRejectStaleAndMismatchedTicketsBeforeLogin() async throws {
        let device = Fixture()
        let old = try await preview(device)
        let fresh = try await preview(device)
        let mop = try await preview(device, "mop")
        let main = try await preview(device, "main-brush")
        device.busy = true
        let blocked = try await RemoteReplacement(["replace-preview", "main-brush"]).run(home: home, open: { device })
        XCTAssertEqual(blocked.json["eligible"] as? Bool, false)
        XCTAssertTrue(blocked.json["preview_id"] is NSNull)
        XCTAssertTrue(blocked.json["expires_at"] is NSNull)
        for (part, id, reason) in [("side-brush", old, "preview_required"),
                                  ("side-brush", mop, "preview_required"),
                                  ("main-brush", main, "preview_required"),
                                  ("mop", UUID().uuidString, "preview_required"),
                                  ("side-brush", fresh, "preview_expired")] {
            let request = try RemoteReplacement(["replace-reset", part, id])
            do {
                _ = try await request.run(home: home, open: { XCTFail("invalid preview"); return device },
                                          now: { Date().addingTimeInterval(301) })
                XCTFail("Should fail")
            } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, reason) }
        }
        XCTAssertTrue(device.writes.isEmpty)
    }

    func testRemoteExpiryDuringNetworkReadsAndManualLock() async throws {
        let device = Fixture()
        let id = try await preview(device)
        let command = try RemoteReplacement(["replace-reset", "side-brush", id])
        let fd = try Replacement.acquireLock(home: home)
        do {
            _ = try await command.run(home: home, open: { XCTFail("manual lock"); return device })
            XCTFail("Manual lock ignored")
        } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, "busy") }
        close(fd)
        var time = Date()
        do {
            _ = try await command.run(home: home, open: { time.addTimeInterval(301); return device },
                                      now: { time }, wait: {})
            XCTFail("Expired while reading")
        } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, "preview_expired") }
        XCTAssertTrue(device.writes.isEmpty)
    }

    func testRemoteBindsDeviceAndStateAndNeverRetriesUncertainRequest() async throws {
        let changes: [(Fixture) -> Void] = [
            { $0.robot = "other" }, { $0.rows[0]["usage_duration"] = 9000 },
            { $0.rows[1]["usage_duration"] = 9001 }, { $0.cleaning.append(99) },
            { $0.replacement.removeLast() }, { $0.rows[0]["reset_btn_switch"] = 0 }, { $0.task = 2 }
        ]
        for change in changes {
            let device = Fixture()
            let id = try await preview(device)
            change(device)
            let command = try RemoteReplacement(["replace-reset", "side-brush", id])
            let result = try await command.run(home: home, open: { device }, wait: {})
            XCTAssertEqual(result.code, 1)
            XCTAssertEqual(result.json["outcome"] as? String, "blocked")
            XCTAssertEqual(result.json["reset_attempted"] as? Bool, false)
            XCTAssertTrue(device.writes.isEmpty)
        }
        let device = Fixture()
        let id = try await preview(device)
        device.loseReply = true
        let command = try RemoteReplacement(["replace-reset", "side-brush", id])
        let result = try await command.run(home: home, open: { device }, wait: {})
        XCTAssertEqual(result.code, 2)
        XCTAssertEqual(result.json["outcome"] as? String, "unverified")
        do {
            _ = try await command.run(home: home, open: { XCTFail("No retry"); return device })
            XCTFail("Replayed after timeout")
        } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, "duplicate_request") }
        XCTAssertEqual(device.writes, [.sideBrush])
    }
}
