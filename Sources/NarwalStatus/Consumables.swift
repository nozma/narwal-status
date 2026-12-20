import Foundation
import NarwalSupport

struct Maintenance {
    enum Kind: String {
        case replacement, cleaning, guidance
    }

    let kind: Kind?
    let secondsUntilThreshold: Int?
    let guidance: String?

    init(type: Int?, itemType: Int?, progress: Bool?, secondsLeft: Int?, guidance: String?) {
        self.guidance = guidance
        // Only combinations observed on the Japanese Z10. Names and subtitles can be localized.
        switch (type, itemType, progress) {
        case (3, 2, true), (2, 2, true), (5, 2, true): // Side brush, mop, main brush
            kind = .replacement
            secondsUntilThreshold = secondsLeft
        case (104, 1, false): // Cleaning tray
            kind = .cleaning
            secondsUntilThreshold = secondsLeft
        default:
            kind = guidance == nil ? nil : .guidance
            secondsUntilThreshold = nil
        }
    }

    var json: Object {
        ["kind": kind?.rawValue as Any,
         "guidance": guidance as Any,
         "seconds_until_threshold": secondsUntilThreshold as Any,
         "threshold_reached": secondsUntilThreshold.map { $0 == 0 } as Any,
         // The list endpoint does not report whether the app is displaying a reminder.
         "reminder_active": NSNull()]
    }
}

struct Part {
    let name: String?
    let used: Int?
    let total: Int?
    let remaining: Int?
    let maintenance: Maintenance

    init(_ item: Reading) {
        name = item.name
        used = item.used
        total = item.total
        let secondsLeft: Int? = if let used, let total { max(0, total - used) } else { nil }
        remaining = item.progress == true ? secondsLeft : nil
        maintenance = Maintenance(
            type: item.type, itemType: item.itemType, progress: item.progress,
            secondsLeft: secondsLeft, guidance: item.guidance
        )
    }

    var hasValues: Bool {
        remaining != nil || maintenance.secondsUntilThreshold != nil || maintenance.guidance != nil
    }

    var json: Object {
        // Keep missing fields explicit and preserve the server's original counters.
        let hours = remaining.map { Double($0) / 3600 }
        let percent = remaining.flatMap { left in total.map { Double(left) * 100 / Double($0) } }
        return ["name": name as Any, "usage_seconds": used as Any, "total_seconds": total as Any,
                "remaining_seconds": remaining as Any, "remaining_hours": hours as Any,
                "remaining_percent": percent as Any, "maintenance": maintenance.json]
    }
}

struct Report {
    let parts: [Part]
    let fetchedAt: Date

    var hasValues: Bool { parts.contains { $0.hasValues } }

    var json: Object {
        let complete = parts.allSatisfy { $0.name != nil && $0.remaining != nil }
        return ["fetched_at": ISO8601DateFormatter().string(from: fetchedAt),
                "status": hasValues ? (complete ? "ok" : "partial") : "no_data",
                "parts": parts.map(\.json)]
    }
}
