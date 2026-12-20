import Foundation
import NarwalSupport

package enum MotionAction: String, CaseIterable {
    case start, pause, resume, stop, dock
}

// Only this closed set can reach a motion topic. The map ID comes from the
// current status of this robot. It is never a CLI argument or a default.
enum RobotMotion: Equatable {
    case start(UInt32), pause, resume, stop, dock

    var topic: String {
        switch self {
        case .start: return "clean/start_clean"
        case .pause: return "task/pause"
        case .resume: return "task/resume"
        case .stop: return "task/force_end"
        case .dock: return "supply/recall"
        }
    }

    var payload: [UInt8] {
        guard case .start(let mapID) = self else { return [] }
        func message(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
            [tag] + variableLength(body.count) + body
        }
        // Whole current map, no room IDs. Sweep only, quiet fan, one pass.
        let zone = message(10, [8, 3])
        let parameters = message(18, [8, 2, 16, 1, 40, 1])
        let item = message(18, zone + parameters + [24, 0])
        var task = [UInt8(8)] + variableLength(Int(mapID))
        task += item
        task += message(26, [8, 0, 40, 0]) // task-local options, Freo Mind off
        task += [40, 1] // TASK_TYPE_GENERAL_SWEEP
        return message(10, task)
    }
}

package struct MotionReceipt {
    package let result: Int?
    package let errorCode: UInt32?

    package init(result: Int?, errorCode: UInt32? = nil) {
        self.result = result
        self.errorCode = errorCode
    }

    static func decode(_ bytes: ArraySlice<UInt8>) throws -> Self {
        let response = try StatusFields(bytes, keeping: [1, 2], framed: true)
        return Self(result: response.code(1), errorCode: response.integers[2].flatMap(UInt32.init(exactly:)))
    }

    package var rejected: Bool {
        (result.map { $0 > 1 } ?? false) || (errorCode ?? 0) != 0
    }
}

extension ManualDevice {
    package func current() async throws -> ControlState {
        let reply = try await StatusConnection.exchange(session(.live), timeout: 7)
        return try ControlState.decode(reply)
    }

    package func perform(_ action: MotionAction, state: ControlState) async throws -> MotionReceipt {
        guard let operation = state.motion(action) else { throw Failure("control", "state_mismatch") }
        return try await send(operation)
    }

    // Only used by the bounded test if telemetry is lost after requesting start.
    package func endTest() async throws -> MotionReceipt {
        try await send(.stop)
    }

    private func send(_ motion: RobotMotion) async throws -> MotionReceipt {
        let reply = try await StatusConnection.exchange(session(.motion(motion)), timeout: 7)
        return try MotionReceipt.decode(reply.payload)
    }
}
