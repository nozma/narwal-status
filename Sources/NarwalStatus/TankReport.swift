import Foundation
import NarwalSupport

struct TankReport {
    private let snapshot: TankSnapshot
    private let cleanStatus, dirtyStatus: String?

    private static let cleanLabels: [Int32: String] = [
        1: "normal", 2: "empty", 3: "not_installed", 4: "abnormal"
    ]
    // The station uses one code for both conditions. Never infer which one.
    private static let dirtyLabels: [Int32: String] = [
        1: "normal", 2: "full_or_not_installed", 3: "abnormal"
    ]

    init(_ snapshot: TankSnapshot) {
        self.snapshot = snapshot
        cleanStatus = snapshot.cleanWater.flatMap { Self.cleanLabels[$0] }
        dirtyStatus = snapshot.dirtyWater.flatMap { Self.dirtyLabels[$0] }
    }

    var hasValues: Bool { cleanStatus != nil || dirtyStatus != nil }

    var json: Object {
        let complete = cleanStatus != nil && dirtyStatus != nil
        let clean: Object = ["code": snapshot.cleanWater as Any, "status": cleanStatus as Any]
        let dirty: Object = ["code": snapshot.dirtyWater as Any, "status": dirtyStatus as Any]
        return ["fetched_at": ISO8601DateFormatter().string(from: snapshot.fetchedAt),
                "status": hasValues ? (complete ? "ok" : "partial") : "no_data",
                "clean_water_tank": clean, "dirty_water_tank": dirty]
    }
}
