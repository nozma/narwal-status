import Foundation
import NarwalSupport

// Control-only fields stay in the manual process. No map contents, job history
// or identifiers are needed in the status JSON.
package struct ControlState {
    package let live: LiveSnapshot
    package let phase: Int?
    package let errorCodes: [UInt32]
    package let errorLevels: [UInt32?]
    package let emptyErrorEntries: Int
    package var hasActiveMap: Bool { (mapID ?? 0) > 0 }
    private let mapID: UInt32?
    private let fault, busy, disturbed, dustProblem: Bool

    init(live: LiveSnapshot, phase: Int? = nil, mapID: UInt32? = nil, fault: Bool = false,
         busy: Bool = false, disturbed: Bool = false, dustProblem: Bool = false,
         errorCodes: [UInt32] = [], errorLevels: [UInt32?] = [], emptyErrorEntries: Int = 0) {
        self.live = live
        self.phase = phase
        self.mapID = mapID
        self.fault = fault
        self.busy = busy
        self.disturbed = disturbed
        self.dustProblem = dustProblem
        self.errorCodes = errorCodes
        self.errorLevels = errorLevels
        self.emptyErrorEntries = emptyErrorEntries
    }

    static func decode(_ reply: StatusExchange.Reply) throws -> Self {
        let live = try StatusPayload.decode(reply.payload, receivedAt: reply.receivedAt)
        let response = try StatusFields(reply.payload, keeping: [2], framed: true)
        guard let data = response.messages[2] else { throw Failure("control", "missing_state") }
        let base = try StatusFields(data, keeping: [3, 6, 20, 21, 30, 31], repeating: [1, 32])
        let task = try base.messages[3].map { try StatusFields($0, keeping: [2, 4, 5, 6, 7, 8, 17]) }
        let phaseField = [2: 4, 3: 5, 4: 7, 5: 6, 6: 8, 17: 17]
        let phase = live.task.flatMap { phaseField[$0] }.flatMap { task?.code($0) }
        let parallel = try (base.repeated[32] ?? []).map { try StatusFields($0, keeping: [1, 2]) }
        let busy = (base.integers[31] ?? 0) != 0 || (task?.integers[2] ?? 0) > 1
            || parallel.contains { $0.code(1) != 1 || ($0.integers[2] ?? 0) != 0 }
        let box = base.code(20)
        let bag = base.code(21)
        let dustProblem = box == 3 || bag == 4 || (box == 2 && bag == 2)
        // A repeated ErrorCode may contain an empty message on a healthy robot.
        // Keep every non-zero code and block on unrecognized non-empty records.
        // Never retain or print the debugDetail string.
        var codes = [UInt32](), levels = [UInt32?]()
        var empty = 0, unknown = false
        for bytes in base.repeated[1] ?? [] {
            if bytes.isEmpty { empty += 1; continue }
            let entry = try StatusFields(bytes, keeping: [1, 2])
            if let code = entry.integers[1].flatMap(UInt32.init(exactly:)), code != 0 {
                codes.append(code)
                levels.append(entry.integers[2].flatMap(UInt32.init(exactly:)))
            } else if bytes.elementsEqual([8, 0]) || bytes.elementsEqual([8, 0, 16, 0]) {
                empty += 1
            } else {
                unknown = true
            }
        }
        return Self(live: live, phase: phase, mapID: base.integers[30].flatMap(UInt32.init(exactly:)),
                    fault: unknown || !codes.isEmpty, busy: busy, disturbed: (base.integers[6] ?? 0) != 0,
                    dustProblem: dustProblem, errorCodes: codes, errorLevels: levels, emptyErrorEntries: empty)
    }

    package var idle: Bool { live.task == 1 && live.paused != true }
    package var contact: Bool { live.contact == 2 || live.contact == 3 }
    package var dockedIdle: Bool { idle && contact && live.idle != 2 && live.idle != 7 }
    package var readyForReplacement: Bool { dockedIdle && !fault && !busy }
    package var cleaningTask: Bool { [2, 3, 4, 5, 6, 17].contains(live.task ?? -1) }

    package var returning: Bool {
        if live.task == 8 || live.task == 10 { return true }
        guard let phase else { return false }
        switch live.task {
        case 2: return [1, 6, 10, 11].contains(phase)
        case 3, 5: return [1, 10, 14, 15].contains(phase)
        case 4: return [1, 14, 16, 17].contains(phase)
        case 6: return [1, 14, 18, 19].contains(phase)
        case 17: return [1, 14, 17, 18].contains(phase)
        default: return false
        }
    }

    // A task can be in self-check or departure before it actually sweeps.
    package var cleaningPhase: Bool {
        guard live.paused != true, let phase else { return false }
        switch live.task {
        case 2: return (3...4).contains(phase)
        case 3, 5: return (7...8).contains(phase)
        case 4, 6, 17: return (7...12).contains(phase)
        default: return false
        }
    }

    package var sweeping: Bool {
        let vacuum = live.task == 2 || (live.task == 17 && (phase == 7 || phase == 8))
        return vacuum && cleaningPhase && live.contact == 1
    }

    package var activity: String? {
        if live.paused == true { return "paused" }
        if returning { return "returning" }
        if dockedIdle { return "idle_at_dock" }
        if idle { return live.contact == 1 ? "idle_away" : "idle" }
        if sweeping { return "sweeping" }
        if live.task == 9 || (live.task == 2 && phase == 7) { return "departing" }
        if live.task == 2 && phase == 8 { return "self_check" }
        if cleaningPhase { return "cleaning" }
        return cleaningTask ? "cleaning_task" : nil
    }

    package var startBlock: String? {
        guard dockedIdle else { return "not_idle_at_dock" }
        guard !busy else { return "another_task" }
        guard !fault else { return "robot_error" }
        guard !disturbed else { return "do_not_disturb" }
        guard ![3, 4, 5].contains(live.idle ?? -1) else { return "check_cleaning_module" }
        guard !dustProblem else { return "check_dust_container" }
        guard let battery = live.batteryPercent, battery >= 20 else { return "battery_low_or_unknown" }
        guard let mapID, mapID > 0 else { return "current_map_id_unavailable" }
        return nil
    }

    func motion(_ action: MotionAction) -> RobotMotion? {
        switch action {
        case .start:
            guard startBlock == nil, let mapID else { return nil }
            return .start(mapID)
        case .pause:
            return cleaningTask && !returning && live.paused != true ? .pause : nil
        case .resume:
            return cleaningTask && !returning && live.paused == true && !fault && !disturbed && !dustProblem
                ? .resume : nil
        case .stop:
            return cleaningTask && !returning ? .stop : nil
        case .dock:
            return idle && !busy && !fault && live.contact == 1 && live.idle != 1 && live.idle != 6
                ? .dock : nil
        }
    }

    package func permits(_ action: MotionAction) -> Bool { motion(action) != nil }
}
