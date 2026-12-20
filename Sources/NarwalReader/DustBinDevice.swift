import Foundation
import NarwalSupport

// GetConsumableInfo_Response has two independent sets of enum values.
// A missing/unknown payload must not be taken as evidence that anything cleared.
package struct DueItems: Equatable {
    package let maintenance: Set<Int>
    package let replacement: Set<Int>
    package let fetchedAt: Date

    package init(maintenance: Set<Int>, replacement: Set<Int>, fetchedAt: Date) {
        self.maintenance = maintenance
        self.replacement = replacement
        self.fetchedAt = fetchedAt
    }

    static func decode(_ reply: StatusExchange.Reply) throws -> Self {
        let lists = try ReminderPayload.decode(reply)
        // Preserve the manual reset's original preconditions, even when a
        // read-only report can safely show an unfamiliar numeric code.
        guard lists.cleaning.allSatisfy({ (1...255).contains($0) }),
              lists.replacement.allSatisfy({ (1...255).contains($0) }) else {
            throw Failure("reminders", "unknown_item")
        }
        return Self(maintenance: Set(lists.cleaning.map(Int.init)),
                    replacement: Set(lists.replacement.map(Int.init)), fetchedAt: lists.fetchedAt)
    }
}

extension ManualDevice {
    package func reminders() async throws -> DueItems {
        try await DueItems.decode(StatusConnection.exchange(session(.reminders)))
    }

    package func isIdle() async throws -> Bool {
        let value = try await StatusConnection.fetch(session(.live))
        return value.task == 1 && value.paused != true
    }

    package func markDustBinCleaned() async throws {
        // A matching response confirms the exchange only. Verify effects separately.
        _ = try await StatusConnection.exchange(session(.dustBinCleaned))
    }
}
