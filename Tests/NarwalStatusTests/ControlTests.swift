import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalControl

final class ControlTests: XCTestCase {
    private func state(_ task: Int = 1, phase: Int? = nil, contact: Int? = 2, pause: Bool? = nil,
                       id: UInt32? = 123456789, battery: Float? = 90, fault: Bool = false,
                       busy: Bool = false, disturbed: Bool = false, dustProblem: Bool = false) -> ControlState {
        let live = LiveSnapshot(fetchedAt: Date(timeIntervalSince1970: 120), batteryPercent: battery, charging: nil, contact: contact,
                                task: task, idle: nil, paused: pause)
        return ControlState(live: live, phase: phase, mapID: id, fault: fault, busy: busy,
                            disturbed: disturbed, dustProblem: dustProblem)
    }

    private var sweep: ControlState { state(17, phase: 7, contact: 1) }
    private var away: ControlState { state(contact: 1) }
    private var returning: ControlState { state(10, contact: 1) }

    private final class Sim: MotionClient {
        var states: [ControlState?]
        var actions = [MotionAction]()
        var lost = Set<MotionAction>()
        var rejectStart = false
        init(_ states: [ControlState?]) { self.states = states }

        func current() async throws -> ControlState {
            guard !states.isEmpty, let next = states.removeFirst() else { throw Failure("mock", "no_state") }
            return next
        }
        func perform(_ action: MotionAction, state: ControlState) async throws -> MotionReceipt {
            XCTAssertTrue(state.permits(action))
            actions.append(action)
            if lost.contains(action) { throw Failure("mock", "reply_lost") }
            return MotionReceipt(result: action == .start && rejectStart ? 4 : 1)
        }
        func endTest() async throws -> MotionReceipt {
            actions.append(.stop)
            return MotionReceipt(result: 1)
        }
        func run(_ command: Command = .testCycle) async -> ControlResult {
            await Controller(robot: self, wait: { _ in }).run(command)
        }
    }

    func testNoArbitraryInputAndGuardedMotion() throws {
        for args in [[], ["start", "1"], ["test-cycle", "start"], ["reset"], ["start_clean"], ["--force"]] {
            XCTAssertThrowsError(try Command(args))
        }
        for action in MotionAction.allCases {
            XCTAssertEqual(try Command([action.rawValue]), .single(action))
        }
        XCTAssertEqual(try Command(["test-cycle"]), .testCycle)
        XCTAssertFalse(state().permits(.dock))
        XCTAssertTrue(away.permits(.dock))
        XCTAssertFalse(sweep.permits(.resume))
        XCTAssertTrue(sweep.permits(.pause))
        XCTAssertTrue(sweep.permits(.stop))
        XCTAssertFalse(sweep.permits(.dock))
        XCTAssertFalse(state(17, phase: 1, contact: 1).permits(.stop))
        XCTAssertFalse(state(2, phase: 6, contact: 1).permits(.pause))
        XCTAssertFalse(state(7).permits(.stop))
    }

    func testSweepTaskUsesCurrentMapWholeMapQuietFanNoMop() throws {
        let motion = try XCTUnwrap(state(id: 300).motion(.start))
        XCTAssertEqual(motion.topic, "clean/start_clean")
        var body = ByteCursor(motion.payload[...])
        XCTAssertEqual(try body.byte(), 10)
        var task = ByteCursor(try body.block())
        XCTAssertTrue(body.bytes.isEmpty)
        XCTAssertEqual(try task.byte(), 8)
        XCTAssertEqual(try task.number(), 300)
        XCTAssertEqual(try task.byte(), 18)
        XCTAssertEqual(try task.block(), [10, 2, 8, 3, 18, 6, 8, 2, 16, 1, 40, 1, 24, 0])
        XCTAssertEqual(task.bytes, [26, 4, 8, 0, 40, 0, 40, 1])
    }

    func testMotionWireFixedTopicsReplyCorrelationAndExpiry() throws {
        for (command, suffix) in [(RobotMotion.pause, "task/pause"), (.resume, "task/resume"),
                                  (.stop, "task/force_end"), (.dock, "supply/recall"), (.start(300), "clean/start_clean")] {
            let session = try StatusSession(token: "fixture", uuid: "u", target: ["productId": "p", "deviceId": "d"],
                                            operation: .motion(command))
            let topic = "/p/d/" + suffix
            var exchange = StatusExchange(session)
            _ = try exchange.receive(0x20, [0, 0, 0])
            guard case .send(let packet) = try exchange.receive(0x90, [0, 1, 0, 0]) else { return XCTFail() }
            var wire = ByteCursor(packet[...])
            XCTAssertEqual(try wire.byte(), 0x30)
            var message = ByteCursor(try wire.block())
            XCTAssertEqual(String(decoding: try message.binary(), as: UTF8.self), topic)
            var props = ByteCursor(try message.block())
            XCTAssertEqual(try props.byte(), 8)
            XCTAssertEqual(String(decoding: try props.binary(), as: UTF8.self), topic + "/response")
            XCTAssertEqual(try props.byte(), 9)
            XCTAssertEqual(try props.binary(), session.correlation[...])
            XCTAssertEqual(props.bytes, [2, 0, 0, 0, 5])
            XCTAssertEqual(try message.byte(), 1)
            XCTAssertEqual(try message.block(), [10, 1, 117, 18, 1, 117])
            XCTAssertEqual(message.bytes, command.payload[...])
            if command != .start(300) { XCTAssertTrue(message.bytes.isEmpty) }
            XCTAssertThrowsError(try exchange.receive(0x90, [0, 1, 0, 0]))
        }
        XCTAssertTrue(try MotionReceipt.decode([1, 0, 8, 4]).rejected)
        XCTAssertFalse(try MotionReceipt.decode([8, 1]).rejected)
    }

    func testStatusDecoderAndParallelGuard() throws {
        func decode(_ extra: [UInt8]) throws -> ControlState {
            let base: [UInt8] = [21, 0, 0, 200, 66, 26, 4, 8, 1, 24, 6, 88, 2, 240, 1, 44] + extra
            let data: [UInt8] = [1, 0, 8, 1, 18, UInt8(base.count)] + base
            return try ControlState.decode(.init(payload: data[...], receivedAt: Date(timeIntervalSince1970: 180)))
        }
        XCTAssertEqual(try decode([130, 2, 2, 8, 1]).motion(.start), .start(44))
        XCTAssertNil(try decode([130, 2, 2, 8, 14, 130, 2, 2, 8, 1]).motion(.start))
        XCTAssertNil(try decode([48, 1]).motion(.start))
        XCTAssertEqual(try decode([10, 0]).motion(.start), .start(44))
        XCTAssertEqual(try decode([10, 2, 8, 0]).motion(.start), .start(44))
        XCTAssertNil(try decode([10, 2, 16, 1]).motion(.start))
        let mixed = try decode([10, 0, 10, 4, 8, 9, 16, 1, 10, 0])
        XCTAssertEqual(mixed.errorCodes, [9])
        XCTAssertEqual(mixed.errorLevels, [1])
        XCTAssertNil(mixed.motion(.start))
        XCTAssertNil(try decode([10, 2, 8, 9]).motion(.start))
    }

    func testBlockedBeforeAnyAction() async {
        for s: ControlState? in [nil, sweep, away, state(id: 0), state(id: nil), state(pause: true),
                                 state(contact: nil), state(battery: 10), state(battery: nil),
                                 state(fault: true), state(busy: true), state(disturbed: true), state(dustProblem: true)] {
            let sim = Sim([s])
            let result = await sim.run()
            XCTAssertEqual(result.exitCode, 1)
            XCTAssertTrue(sim.actions.isEmpty)
        }
    }

    func testTrialWithExplicitReturnAndAutomaticReturn() async throws {
        for automatic in [true, false] {
            let bot = Sim([state(), state(17, phase: 16), sweep, automatic ? returning : away, returning, state()])
            let result = await bot.run()
            XCTAssertEqual(bot.actions, automatic ? [.start, .stop] : [.start, .stop, .dock])
            XCTAssertEqual(result.exitCode, 0)
            let json = String(decoding: try JSONSerialization.data(withJSONObject: result.json), as: UTF8.self)
            XCTAssertFalse(json.contains("123456789"))
        }
    }

    func testSelfCheckAndRepeatedDepartureDoNotCountAsSweeping() async throws {
        let checking = state(2, phase: 8)
        let departing = state(2, phase: 7, contact: 1)
        let sweeping = state(2, phase: 3, contact: 1)
        let bot = Sim([state(), checking, checking, departing, departing, sweeping,
                       away, returning, state()])
        let result = await bot.run()
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(bot.actions, [.start, .stop, .dock])
        let observations = try XCTUnwrap(result.json["observations"] as? [Object])
        XCTAssertEqual(observations.compactMap { $0["activity"] as? String },
                       ["idle_at_dock", "self_check", "self_check", "departing", "departing", "sweeping",
                        "idle_away", "returning", "idle_at_dock"])
    }

    func testInterruptedTrialDoesNotLeaveAPendingStart() async {
        let bot = Sim([state(), state(), state()])
        let ctl = Controller(robot: bot, interrupted: { !bot.actions.isEmpty }, wait: { _ in })
        let result = await ctl.run(.testCycle)
        XCTAssertEqual(bot.actions, [.start, .stop])
        XCTAssertEqual(result.exitCode, 2)
    }

    func testLostRepliesAndReadFailureDoNotRepeatOrAbandonStart() async {
        let bot = Sim([state(), sweep, away, state()])
        bot.lost = [.start, .stop, .dock]
        let result = await bot.run()
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(bot.actions, [.start, .stop, .dock])
        let offline = Sim([state(), nil, nil, state()])
        let partial = await offline.run()
        XCTAssertEqual(offline.actions, [.start, .stop])
        XCTAssertEqual(partial.exitCode, 2)
    }

    func testRejectAndNoTransitionNeverCountAsSuccess() async {
        let denied = Sim([state(), state()])
        denied.rejectStart = true
        let result = await denied.run()
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertEqual(denied.actions, [.start])
        let same = Sim(Array(repeating: state(), count: 7))
        let unchanged = await same.run()
        XCTAssertEqual(unchanged.exitCode, 2)
        XCTAssertEqual(same.actions, [.start])
    }

    func testSingleCommandsRequireObservedChanges() async {
        let paused = state(17, phase: 7, contact: 1, pause: true)
        for (action, old, new) in [(MotionAction.pause, sweep, paused), (.resume, paused, sweep),
                                   (.stop, paused, away), (.dock, away, state()), (.start, state(), sweep)] {
            let bot = Sim([old, new])
            let result = await bot.run(.single(action))
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertEqual(bot.actions, [action])
        }
        let stuck = Sim([state(), sweep, sweep, sweep, sweep, paused])
        let result = await stuck.run()
        XCTAssertEqual(stuck.actions, [.start, .stop, .pause])
        XCTAssertEqual(result.exitCode, 2)
    }
}
