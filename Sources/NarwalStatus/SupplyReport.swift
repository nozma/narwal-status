import Foundation
import NarwalSupport

struct SupplyReport {
    let fetchedAt: Date
    let bagStatus, detergentStatus, heavyStatus: String?
    let healthScore: Float?
    let heavyPercent: Int?

    private static let bagLabels = [
        1: "installed", 2: "not_installed", 3: "replacement_suggested", 4: "abnormal"
    ]
    // The two detergent enums reverse the meaning of codes 1 and 2.
    private static let detergentLabels = [
        1: "installed_not_empty", 2: "not_installed", 3: "empty", 4: "running_low", 5: "not_in_use"
    ]
    private static let heavyLabels = [
        1: "not_installed", 2: "installed_not_empty", 3: "empty", 4: "running_low"
    ]

    init(_ snapshot: SupplySnapshot) {
        fetchedAt = snapshot.fetchedAt
        bagStatus = snapshot.stationBag.flatMap { Self.bagLabels[$0] }
        detergentStatus = snapshot.detergent.flatMap { Self.detergentLabels[$0] }
        heavyStatus = snapshot.heavyDetergent.flatMap { Self.heavyLabels[$0] }

        healthScore = snapshot.stationBagHealth.flatMap {
            (snapshot.stationBag == 1 || snapshot.stationBag == 3) && (0...100).contains($0) ? $0 : nil
        }
        // The Z10 reported 100 with no heavy detergent installed. Require an
        // explicit, consistent reading. An empty state alone never supplies a zero.
        heavyPercent = snapshot.heavyDetergentPercent.flatMap { percent in
            switch (snapshot.heavyDetergent, percent) {
            case (2, 1...100), (3, 0), (4, 1...99): return percent
            default: return nil
            }
        }
    }

    var hasValues: Bool {
        bagStatus != nil || detergentStatus != nil || heavyStatus != nil
    }

    var json: Object {
        let bagComplete = healthScore != nil || bagStatus == "not_installed" || bagStatus == "abnormal"
        let heavyComplete = heavyStatus == "not_installed" || heavyPercent != nil
        let complete = bagComplete && detergentStatus != nil && heavyComplete
        let bag: Object = ["status": bagStatus as Any, "health_score": healthScore as Any]
        let detergent: Object = ["status": detergentStatus as Any, "remaining_percent": NSNull()]
        let heavy: Object = ["status": heavyStatus as Any, "remaining_percent": heavyPercent as Any]
        let floor: Object = ["status": NSNull(), "remaining_percent": NSNull()]
        return ["fetched_at": ISO8601DateFormatter().string(from: fetchedAt),
                "status": hasValues ? (complete ? "ok" : "partial") : "no_data",
                "station_dust_bag": bag, "detergent": detergent,
                "heavy_duty_detergent": heavy, "wood_floor_maintenance_solution": floor]
    }
}
