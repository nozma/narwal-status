import Foundation
import NarwalReader
import NarwalSupport

protocol DustBinClient {
    func reminders() async throws -> DueItems
    func parts() async throws -> Snapshot
    func isIdle() async throws -> Bool
    func markDustBinCleaned() async throws
}
extension ManualDevice: DustBinClient {}

struct BinCounters {
    let usage: Int
    let fetchedAt: Date
    private let others: [Int: Int]

    init(_ snapshot: Snapshot) throws {
        // This is the REST identifier observed for Dust Bin on the Japanese Z10.
        // Do not accept Dust Bin Filter, Disposable dust bag, or a name alone.
        let candidates = snapshot.parts.filter { $0.type == 101 || $0.name == "Dust Bin" }
        guard candidates.count == 1, let bin = candidates.first,
              bin.name == "Dust Bin", bin.type == 101, bin.itemType == 1,
              bin.progress == false, let value = bin.used else {
            throw Failure("consumables", "dust_bin_not_confirmed")
        }
        usage = value
        fetchedAt = snapshot.fetchedAt
        var counts = [Int: Int]()
        for part in snapshot.parts where part.type != 101 {
            guard let type = part.type, let used = part.used, counts[type] == nil else {
                throw Failure("consumables", "ambiguous_counters")
            }
            counts[type] = used
        }
        others = counts
    }

    func otherCountersChanged(from before: Self) -> Bool { others != before.others }
}

struct BinState {
    let due: DueItems?
    let counters: BinCounters?
    var needsCleaning: Bool? { due?.maintenance.contains(1) }
    var complete: Bool { due != nil && counters != nil }

    var json: Object {
        let format = ISO8601DateFormatter()
        return ["maintenance_due": needsCleaning as Any,
                "usage_seconds": counters?.usage as Any,
                "mqtt_fetched_at": due.map { format.string(from: $0.fetchedAt) } as Any,
                "rest_fetched_at": counters.map { format.string(from: $0.fetchedAt) } as Any]
    }

    func otherRemindersChanged(from before: Self) -> Bool? {
        guard let due, let old = before.due else { return nil }
        return due.maintenance.subtracting([1]) != old.maintenance.subtracting([1])
            || due.replacement != old.replacement
    }
}

struct DustBin {
    enum Mode {
        case check, reset

        init(_ args: [String]) throws {
            switch args {
            case ["check"]: self = .check
            case ["reset"]: self = .reset
            default: throw Failure("arguments", "usage_error")
            }
        }
    }

    struct Result {
        let json: Object
        let exitCode: Int32
    }

    let device: DustBinClient

    func run(_ mode: Mode, waitForUpdate: () async throws -> Void = {
        try await Task.sleep(nanoseconds: 3_000_000_000)
    }) async throws -> Result {
        let counters = try await BinCounters(device.parts())
        let due = try await device.reminders()
        let before = BinState(due: due, counters: counters)
        var report: Object = ["target": "dust_bin", "before": before.json, "reset_attempted": false]
        if mode == .check {
            report["outcome"] = "read_only"
            return Result(json: report, exitCode: 0)
        }
        guard try await device.isIdle() else {
            report["outcome"] = "not_idle"
            return Result(json: report, exitCode: 1)
        }

        // An explicit, manual reset can also be used after cleaning when the
        // visible counter is already zero. Neither a reply nor 0 -> 0 proves a reset.
        report["reset_attempted"] = true
        do {
            try await device.markDustBinCleaned()
            report["matched_response"] = true
        } catch {
            // The device might have received the request. Do not publish again.
            report["matched_response"] = false
        }
        try? await waitForUpdate()
        let newDue = try? await device.reminders()
        let newCounters = try? await BinCounters(device.parts())
        let after = BinState(due: newDue, counters: newCounters)
        report["after"] = after.json
        let cleared = due.maintenance.contains(1) ? after.needsCleaning.map { !$0 } : nil
        let reset = counters.usage > 0 ? newCounters.map { $0.usage == 0 } : nil
        let otherReminders = after.otherRemindersChanged(from: before)
        let otherCounters = newCounters?.otherCountersChanged(from: counters)
        report["reminder_cleared"] = cleared as Any
        report["counter_reset"] = reset as Any
        report["other_reminders_changed"] = otherReminders as Any
        report["other_counters_changed"] = otherCounters as Any

        let outcome: String
        if otherReminders == true || otherCounters == true { outcome = "other_changes_observed" }
        else if !after.complete { outcome = "readback_incomplete" }
        else if cleared == true && reset == true { outcome = "verified" }
        else if cleared == true || reset == true { outcome = "partially_verified" }
        else { outcome = "unverified" }
        report["outcome"] = outcome
        return Result(json: report, exitCode: outcome == "verified" ? 0 : 2)
    }
}
