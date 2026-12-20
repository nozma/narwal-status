import Foundation
import NarwalSupport

struct ReminderReport {
    private let snapshot: ReminderSnapshot

    init(_ snapshot: ReminderSnapshot) {
        self.snapshot = snapshot
    }

    var json: Object {
        // Only the replacement code 3 has been observed and cross-checked
        // against the Japanese Z10. The cleaning list has a separate namespace.
        var complete = true
        func item(_ code: Int32, name: String?) -> Object {
            if name == nil { complete = false }
            return ["code": code, "name": name as Any]
        }
        let cleaning = snapshot.cleaning.map { item($0, name: nil) }
        let replacement = snapshot.replacement.map { item($0, name: $0 == 3 ? "Anti-tangle side brush" : nil) }
        return ["fetched_at": ISO8601DateFormatter().string(from: snapshot.fetchedAt),
                "status": complete ? "ok" : "partial",
                "cleaning": cleaning, "replacement": replacement]
    }
}
