import Foundation
import NarwalReader
import NarwalSupport

protocol MotionClient {
    func current() async throws -> ControlState
    func perform(_ action: MotionAction, state: ControlState) async throws -> MotionReceipt
    func endTest() async throws -> MotionReceipt
}
extension ManualDevice: MotionClient {}

enum Command: Equatable {
    case single(MotionAction)
    case testCycle

    init(_ args: [String]) throws {
        guard args.count == 1 else { throw Failure("arguments", "usage_error") }
        if args[0] == "test-cycle" { self = .testCycle }
        else if let action = MotionAction(rawValue: args[0]) { self = .single(action) }
        else { throw Failure("arguments", "usage_error") }
    }
}

struct ControlResult {
    let json: Object
    let exitCode: Int32
}

// The controller owns one invocation. Polls are always reads. Commands are not retried.
final class Controller {
    private let robot: MotionClient
    private let wait: (UInt64) async -> Void
    private let interrupted: () -> Bool
    private let progress: (String) -> Void
    private let afterExchange: () -> Void
    private let now = { ProcessInfo.processInfo.systemUptime }
    private var observations = [Object]()
    private var actions = [Object]()
    private var attempted = Set<MotionAction>()
    private var sawCleaning = false
    private var sawSweep = false

    init(robot: MotionClient, interrupted: @escaping () -> Bool = { false },
         afterExchange: @escaping () -> Void = {},
         progress: @escaping (String) -> Void = { _ in },
         wait: @escaping (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000_000) }) {
        self.robot = robot
        self.wait = wait
        self.interrupted = interrupted
        self.afterExchange = afterExchange
        self.progress = progress
    }

    private func observe() async -> ControlState? {
        guard let s = try? await robot.current() else {
            observations.append(["error": "status_unavailable"])
            return nil
        }
        let live = s.live
        observations.append([
            "fetched_at": ISO8601DateFormatter().string(from: live.fetchedAt),
            "activity": s.activity as Any,
            "task": live.task as Any, "phase": s.phase as Any,
            "station_contact": live.contact as Any, "paused": live.paused as Any,
            "battery_percent": live.batteryPercent as Any,
            "has_active_map": s.hasActiveMap, "error_codes": s.errorCodes,
            "error_levels": s.errorLevels, "empty_error_entries": s.emptyErrorEntries,
        ])
        if s.cleaningTask && !s.returning { sawCleaning = true }
        if s.sweeping { sawSweep = true }
        return s
    }

    private func issue(_ action: MotionAction, from state: ControlState?) async -> MotionReceipt? {
        guard attempted.insert(action).inserted else { return nil }
        defer { afterExchange() }
        progress(action.rawValue)
        var record: Object = ["command": action.rawValue]
        let receipt: MotionReceipt?
        if let state {
            receipt = try? await robot.perform(action, state: state)
        } else if action == .stop && attempted.contains(.start) {
            receipt = try? await robot.endTest()
        } else { return nil }
        record["response_received"] = receipt != nil
        record["result_code"] = receipt?.result as Any
        record["error_code"] = receipt?.errorCode as Any
        actions.append(record)
        return receipt
    }

    private func finish(_ outcome: String, _ code: Int32 = 2) -> ControlResult {
        ControlResult(json: ["outcome": outcome, "actions": actions, "observations": observations,
                             "cleaning_task_observed": sawCleaning, "sweep_observed": sawSweep],
                      exitCode: code)
    }

    func run(_ command: Command) async -> ControlResult {
        guard let before = await observe() else { return finish("preflight_failed", 1) }
        guard !interrupted() else { return finish("cancelled", 1) }
        switch command {
        case .testCycle:
            if let block = before.startBlock { return finish(block, 1) }
            return await trial(before)
        case .single(let action):
            guard before.permits(action) else {
                return finish(action == .start ? before.startBlock ?? "start_blocked" : "state_mismatch", 1)
            }
            let reply = await issue(action, from: before)
            if reply?.rejected == true { return finish("command_rejected", 1) }
            for _ in 0..<(action == .dock ? 18 : 5) {
                await wait(action == .dock ? 4 : 2)
                guard let state = await observe() else { break }
                let confirmed: Bool
                switch action {
                case .start: confirmed = sawSweep
                case .pause: confirmed = state.cleaningTask && state.live.paused == true
                case .resume: confirmed = state.cleaningPhase && state.live.paused != true
                case .stop: confirmed = state.idle || state.returning
                case .dock: confirmed = state.dockedIdle
                }
                if confirmed { return finish("verified", 0) }
            }
            return finish("unverified")
        }
    }

    private func trial(_ before: ControlState) async -> ControlResult {
        let startTime = now()
        let reply = await issue(.start, from: before)
        if let code = reply?.result, code > 1 {
            _ = await observe()
            return finish("start_rejected", 1)
        }

        // Start may already have arrived if its acknowledgement was lost.
        // Never issue a second start. Allow a short self-check/departure period.
        var last: ControlState?
        for _ in 0..<6 {
            if interrupted() || now() - startTime >= 18 { break }
            await wait(2)
            last = await observe()
            guard let state = last else { break }
            if sawSweep || state.returning || state.live.paused == true { break }
            if !state.idle && !state.cleaningTask && ![9, 13].contains(state.live.task ?? -1) { break }
            if sawCleaning && state.idle { break }
        }

        if let state = last, state.permits(.stop) {
            _ = await issue(.stop, from: state)
        } else if last?.live.task == nil || last?.live.task == 9 || last?.live.task == 13
                    || (interrupted() && !sawCleaning && last?.dockedIdle == true) {
            // Loss of telemetry, interruption or a stalled departure during our own test.
            _ = await issue(.stop, from: nil)
        } else if last?.dockedIdle == true && !sawCleaning {
            return finish("start_not_observed")
        }
        return await settle()
    }

    private func settle() async -> ControlResult {
        let deadline = now() + 90
        var stillCleaning = 0
        for _ in 0..<20 {
            await wait(attempted.contains(.dock) ? 4 : 2)
            guard now() < deadline else { break }
            guard let state = await observe() else { continue }
            if state.dockedIdle {
                if sawSweep && attempted.contains(.stop) { return finish("stopped_and_docked", 0) }
                return finish("docked_sweep_or_stop_unverified")
            }
            if state.returning { stillCleaning = 0; continue }
            if state.permits(.dock) && !attempted.contains(.dock) {
                let reply = await issue(.dock, from: state)
                if reply?.rejected == true { return finish("dock_rejected") }
            } else if state.permits(.stop) && !attempted.contains(.stop) && !attempted.contains(.dock) {
                _ = await issue(.stop, from: state)
            } else if state.permits(.pause) && attempted.contains(.stop) && !attempted.contains(.dock) {
                stillCleaning += 1
                if stillCleaning >= 3 {
                    // One fallback pause only if fresh reads still show an active clean.
                    _ = await issue(.pause, from: state)
                    await wait(2)
                    let paused = await observe()
                    return finish(paused?.live.paused == true ? "paused_check_app" : "check_app_now")
                }
            } else if state.live.paused == true {
                return finish("paused_check_app")
            }
        }
        return finish("check_app_now")
    }
}
