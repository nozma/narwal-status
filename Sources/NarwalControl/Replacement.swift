import Foundation
import NarwalReader
import NarwalSupport

extension ReplacementPart {
    package var confirmation: String { "reset " + rawValue }
}

package struct ReplacementRequest {
    package enum Mode: String { case preview, reset }
    package let mode: Mode
    let part: ReplacementPart

    package init(_ args: [String]) throws {
        guard args.count == 2, let mode = Mode(rawValue: args[0]),
              let part = ReplacementPart(rawValue: args[1]) else {
            throw Failure("arguments", "usage_error")
        }
        self.mode = mode
        self.part = part
    }
}

protocol ReplacementClient {
    func parts() async throws -> Snapshot
    func replacementReminders() async throws -> ReminderSnapshot
    func current() async throws -> ControlState
    func markReplaced(_ part: ReplacementPart) async throws
}
extension ManualDevice: ReplacementClient {}

// Keep identifiers and the other rows out of stdout. A missing counter must
// never be interpreted as zero, especially in the first read after a write.
struct Counters {
    struct Counter: Equatable, Encodable {
        let name: String
        let category: Int
        let used, total: Int?
    }

    let used, total: Int
    let resetButton: Bool?
    let others: [Int: Counter]
    let fetchedAt: Date

    init(_ snapshot: Snapshot, part: ReplacementPart) throws {
        let candidates = snapshot.parts.filter { $0.type == part.cloudType || $0.name == part.cloudName }
        guard candidates.count == 1, let target = candidates.first,
              target.type == part.cloudType, target.name == part.cloudName, target.itemType == 2,
              target.progress == true, let used = target.used, let total = target.total, total > 0 else {
            throw Failure("replacement", "target_not_confirmed")
        }
        var others = [Int: Counter]()
        for row in snapshot.parts where row.type != part.cloudType {
            guard let type = row.type, let name = row.name, let category = row.itemType,
                  others[type] == nil else {
                throw Failure("replacement", "incomplete_or_ambiguous_counters")
            }
            // Guidance-only rows may have no duration at all. Preserve that distinction.
            others[type] = Counter(name: name, category: category, used: row.used, total: row.total)
        }
        // A single-row response cannot establish that the other two timers are intact.
        for other in ReplacementPart.allCases where other != part {
            guard let row = others[other.cloudType], row.name == other.cloudName,
                  row.category == 2, row.used != nil, row.total != nil else {
                throw Failure("replacement", "incomplete_or_ambiguous_counters")
            }
        }
        self.used = used
        self.total = total
        resetButton = target.resetButton
        self.others = others
        fetchedAt = snapshot.fetchedAt
    }
}

struct Inspection {
    let counters: Counters
    let reminders: ReminderSnapshot
    let state: ControlState

    var block: String? {
        guard counters.resetButton == true else { return "reset_not_enabled" }
        guard counters.used > 0 else { return "already_zero" }
        guard state.readyForReplacement else { return "not_ready_at_dock" }
        return nil
    }

    func unchanged(since previous: Inspection) -> Bool {
        counters.used == previous.counters.used && counters.total == previous.counters.total
            && counters.others == previous.counters.others
            && reminders.cleaning.sorted() == previous.reminders.cleaning.sorted()
            && reminders.replacement.sorted() == previous.reminders.replacement.sorted()
    }
}

package struct Replacement {
    // Serialize manual and remote replacements across processes, including the readback.
    package static func acquireLock(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Int32 {
        let file = home.appendingPathComponent("Library/Application Support/Narwal Status/replace.lock")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(file.path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("replacement", errno == EWOULDBLOCK ? "busy" : "lock_failed") }
        return fd
    }

    package struct Result {
        package let json: Object
        package let exitCode: Int32
    }

    let device: ReplacementClient

    package init(device: ManualDevice) { self.device = device }
    init(client: ReplacementClient) { device = client }

    func inspect(_ part: ReplacementPart, beforeStatus: () throws -> Void = {}) async throws -> Inspection {
        let counters = try await Counters(device.parts(), part: part)
        let reminders = try await device.replacementReminders()
        // Read the dock and task last, immediately before the possible write.
        try beforeStatus()
        let state = try await device.current()
        return Inspection(counters: counters, reminders: reminders, state: state)
    }

    private func observation(_ counters: Counters?, _ reminders: ReminderSnapshot?, code: Int32) -> Object {
        let format = ISO8601DateFormatter()
        return [
            "usage_seconds": counters?.used as Any, "total_seconds": counters?.total as Any,
            "reset_button_enabled": counters?.resetButton as Any,
            "checked_parts": counters.map { $0.others.count + 1 } as Any,
            "replacement_code_present": reminders.map { $0.replacement.contains(code) } as Any,
            "rest_fetched_at": counters.map { format.string(from: $0.fetchedAt) } as Any,
            "mqtt_fetched_at": reminders.map { format.string(from: $0.fetchedAt) } as Any
        ]
    }

    func report(_ part: ReplacementPart, _ initial: Inspection) -> Object {
        let code = Int32(part.replacementCode)
        let format = ISO8601DateFormatter()
        return [
            "target": part.rawValue, "name": part.cloudName, "replacement_code": code,
            "replacement_code_basis": part.reminderObservedOnZ10 ? "z10_reminder" : "reference_only",
            "reset_attempted": false, "eligible": initial.block == nil,
            "block_reason": initial.block as Any,
            "docked_idle": initial.state.dockedIdle,
            "status_fetched_at": format.string(from: initial.state.live.fetchedAt),
            "before": observation(initial.counters, initial.reminders, code: code)
        ]
    }

    package func run(_ request: ReplacementRequest,
             confirm: (ReplacementPart, Int) -> String? = { _, _ in nil },
             wait: () async throws -> Void = { try await Task.sleep(nanoseconds: 3_000_000_000) })
        async throws -> Result {
        let part = request.part
        let initial = try await inspect(part)
        var report = report(part, initial)
        func finish(_ outcome: String, _ exitCode: Int32) -> Result {
            report["outcome"] = outcome
            return Result(json: report, exitCode: exitCode)
        }
        if request.mode == .preview { return finish("preview", 0) }
        guard initial.block == nil else { return finish("blocked", 1) }
        guard confirm(part, initial.counters.used) == part.confirmation else { return finish("cancelled", 1) }

        let before = try await inspect(part)
        report = self.report(part, before)
        guard before.block == nil, before.unchanged(since: initial) else {
            report["eligible"] = false
            report["block_reason"] = before.block ?? "state_changed"
            return finish("blocked", 1)
        }
        return try await send(part, before: before, wait: wait)
    }

    func send(_ part: ReplacementPart, before: Inspection, wait: () async throws -> Void,
              afterExchange: () -> Void = {}) async throws -> Result {
        guard before.block == nil else { throw Failure("replacement", "state_changed") }
        let code = Int32(part.replacementCode)
        var report = report(part, before)
        func finish(_ outcome: String, _ exitCode: Int32) -> Result {
            report["outcome"] = outcome
            return Result(json: report, exitCode: exitCode)
        }
        try Task.checkCancellation()
        report["reset_attempted"] = true
        let matched: Bool
        do {
            try await device.markReplaced(part)
            matched = true
        } catch {
            // The robot might already have received the request. Never resend.
            matched = false
        }
        afterExchange()
        report["matched_response"] = matched
        try? await wait()
        let reminders = try? await device.replacementReminders()
        let counters = try? await Counters(device.parts(), part: part)
        report["after"] = observation(counters, reminders, code: code)

        let wasDue = before.reminders.replacement.contains(code)
        let absent = reminders.map { !$0.replacement.contains(code) }
        let reset = counters.flatMap { $0.total == before.counters.total ? $0.used == 0 : nil }
        let otherCounters = counters.map { $0.others != before.counters.others }
        let otherReminders = reminders.map { after in
            after.cleaning.sorted() != before.reminders.cleaning.sorted()
                || after.replacement.filter { $0 != code }.sorted()
                    != before.reminders.replacement.filter { $0 != code }.sorted()
        }
        report["counter_reset"] = reset as Any
        report["reminder_cleared"] = wasDue ? absent as Any : NSNull()
        report["other_counters_changed"] = otherCounters as Any
        report["other_reminders_changed"] = otherReminders as Any
        if otherCounters == true || otherReminders == true { return finish("other_changes_observed", 2) }
        guard let reset, let absent else { return finish("readback_incomplete", 2) }
        if matched && reset && absent { return finish("verified", 0) }
        if reset != absent && wasDue { return finish("partially_verified", 2) }
        return finish("unverified", 2)
    }
}
