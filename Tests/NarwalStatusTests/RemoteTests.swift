import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalControl

final class RemoteTests: XCTestCase {
    private var directory: URL!
    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private final class Robot: MotionClient {
        var states = [ControlState]()
        var sent = [MotionAction]()
        var loseReply = false
        func current() async throws -> ControlState {
            guard !states.isEmpty else { throw Failure("mock", "no_state") }
            return states.removeFirst()
        }
        func perform(_ action: MotionAction, state: ControlState) async throws -> MotionReceipt {
            sent.append(action)
            if loseReply { throw Failure("mock", "lost") }
            return MotionReceipt(result: 1)
        }
        func endTest() async throws -> MotionReceipt { XCTFail("No emergency route"); throw Failure("mock", "bad") }
    }
    private func state(_ task: Int, _ contact: Int) -> ControlState {
        let value = LiveSnapshot(fetchedAt: Date(timeIntervalSince1970: 120), batteryPercent: 90, charging: nil,
                                 contact: contact, task: task, idle: nil, paused: nil)
        return ControlState(live: value, phase: task == 2 ? 3 : nil, mapID: 424242)
    }
    func testOnlyThreeActionsAndCanonicalRequestID() throws {
        let id = UUID().uuidString
        for invalid in [[], ["start"], ["stop", "1"], ["pause", id], ["resume", id],
                        ["authorize", id], ["setup", id], ["test-cycle", id], ["reset", id],
                        ["start", id, "extra"], ["start", "00000000-0000-0000-0000-000000000000"]] {
            XCTAssertThrowsError(try RemoteRequest(invalid))
        }
        XCTAssertEqual(try RemoteRequest(["start", id.lowercased()]), try RemoteRequest(["start", id]))
    }
    func testPreviewAndBlockedActionsSendNothing() async throws {
        let bot = Robot()
        bot.states = [state(1, 2), state(1, 2)]
        let preview = try await RemoteRequest(["preview"]).run(directory: directory, open: { bot })
        XCTAssertEqual(preview.json["allowed"] as? [String], ["start"])
        XCTAssertEqual(preview.json["attempted"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let result = try await RemoteRequest(["stop", UUID().uuidString]).run(directory: directory, open: { bot })
        XCTAssertEqual(result.json["outcome"] as? String, "state_mismatch")
        XCTAssertEqual(result.json["attempted"] as? Bool, false)
        XCTAssertTrue(bot.sent.isEmpty)
    }
    func testVerifiedActionsAndReleaseBeforeReadback() async throws {
        let docked = state(1, 2), cleaning = state(2, 1), away = state(1, 1)
        for (action, old, new) in [(MotionAction.start, docked, cleaning), (.stop, cleaning, away), (.dock, away, docked)] {
            let bot = Robot()
            bot.states = [old, new]
            let request = try RemoteRequest([action.rawValue, UUID().uuidString])
            let result = try await request.run(directory: directory, open: { bot }, wait: { _ in
                do { let lease = try RemoteLease(directory: self.directory, id: UUID()); lease.release() }
                catch { XCTFail("Still locked during readback") }
            })
            XCTAssertEqual(bot.sent, [action])
            XCTAssertEqual(result.json["outcome"] as? String, "verified")
            XCTAssertEqual(result.json["attempted"] as? Bool, true)
            let wire = String(decoding: try JSONSerialization.data(withJSONObject: result.json), as: UTF8.self)
            XCTAssertFalse(wire.contains("424242"))
        }
    }
    func testDuplicateEvenAfterTimeoutDoesNotReopenOrSend() async throws {
        let bot = Robot()
        bot.states = [state(1, 2)]
        bot.loseReply = true
        let id = UUID().uuidString
        let request = try RemoteRequest(["start", id])
        let result = try await request.run(directory: directory, open: { bot }, wait: { _ in })
        XCTAssertEqual(result.code, 2)
        XCTAssertEqual(result.json["outcome"] as? String, "unverified")
        for command in ["start", "dock"] {
            do {
                _ = try await RemoteRequest([command, id.lowercased()]).run(directory: directory, open: {
                    XCTFail("Duplicate reached login"); return bot
                })
                XCTFail("Replay allowed")
            } catch let e as Failure { XCTAssertEqual(e.json["error"] as? String, "duplicate_request") }
        }
        XCTAssertEqual(bot.sent, [.start])
    }
    func testConcurrentRequestsDoNotQueueAndMarkersExpire() throws {
        let id = UUID()
        let lease = try RemoteLease(directory: directory, id: id)
        XCTAssertThrowsError(try RemoteLease(directory: directory, id: UUID())) {
            XCTAssertEqual(($0 as? Failure)?.json["error"] as? String, "busy")
        }
        lease.release()
        let next = try RemoteLease(directory: directory, id: id, now: Date().addingTimeInterval(86500))
        next.release()
    }
}
