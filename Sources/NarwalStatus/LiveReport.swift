import Foundation
import NarwalSupport

struct LiveReport {
    let fetchedAt: Date
    let battery: Float?
    let charging, contact, task, idle: String?
    let paused: Bool?

    // Labels describe protocol values. In particular "full" is a separate code,
    // not an inference from battery percentage or docking contact.
    private static let chargingLabels = [
        1: "charging", 2: "discharging", 3: "not_charging", 4: "full", 5: "battery_protection"
    ]
    private static let contactLabels = [1: "not_docked", 2: "docked", 3: "charging_contact"]
    private static let taskLabels = [
        1: "idle", 2: "vacuuming", 3: "mopping", 4: "vacuum_then_mop", 5: "vacuum_and_mop",
        6: "smart_cleaning", 7: "mapping", 8: "parking", 9: "departing", 10: "returning_to_dock",
        11: "network_setup", 12: "updating", 13: "relocalizing", 14: "washing_or_drying_mop",
        15: "pairing", 16: "updating_map", 17: "composite_cleaning", 19: "emptying_dustbin",
        20: "drying_station_bag", 28: "waiting_for_command"
    ]
    private static let idleLabels = [
        1: "in_station", 2: "outside_station", 3: "cleaning_module_missing",
        4: "sweep_module_missing", 5: "mop_module_missing",
        6: "low_power_in_station", 7: "low_power_outside_station"
    ]

    init(_ snapshot: LiveSnapshot) {
        fetchedAt = snapshot.fetchedAt
        battery = snapshot.batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        charging = snapshot.charging.flatMap { Self.chargingLabels[$0] }
        contact = snapshot.contact.flatMap { Self.contactLabels[$0] }
        task = snapshot.task.flatMap { Self.taskLabels[$0] }
        idle = snapshot.task == 1 ? snapshot.idle.flatMap { Self.idleLabels[$0] } : nil
        paused = snapshot.paused
    }

    var hasValues: Bool {
        battery != nil || charging != nil || contact != nil || task != nil || paused != nil
    }

    var json: Object {
        let complete = battery != nil && charging != nil && contact != nil && task != nil
        return ["fetched_at": ISO8601DateFormatter().string(from: fetchedAt),
                "status": hasValues ? (complete ? "ok" : "partial") : "no_data",
                "battery_percent": battery as Any, "charging_status": charging as Any,
                "station_contact": contact as Any, "task": task as Any,
                "idle_status": idle as Any, "paused": paused as Any]
    }
}
