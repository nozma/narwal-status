import NarwalSupport

// Only the three timed replacement rows observed on the Japanese Freo Z10.
// Never derive an MQTT enum from an arbitrary cloud type or reminder.
package enum ReplacementPart: String, CaseIterable {
    case sideBrush = "side-brush"
    case mainBrush = "main-brush"
    case mop

    package var cloudType: Int {
        switch self {
        case .sideBrush: return 3
        case .mainBrush: return 5
        case .mop: return 2
        }
    }

    package var cloudName: String {
        switch self {
        case .sideBrush: return "Anti-tangle side brush"
        case .mainBrush: return "Zero-tangling floating brush"
        case .mop: return "Silver Ion Mop"
        }
    }

    package var replacementCode: UInt8 {
        switch self {
        case .sideBrush: return 3
        case .mainBrush: return 5
        case .mop: return 2
        }
    }

    // This concerns reminder identification, not proof of a successful reset.
    package var reminderObservedOnZ10: Bool { self == .sideBrush }
}

extension ManualDevice {
    package func replacementReminders() async throws -> ReminderSnapshot {
        try await StatusConnection.fetchReminders(session(.reminders))
    }

    package func markReplaced(_ part: ReplacementPart) async throws {
        // A correlated response is a receipt, not evidence of a counter reset.
        _ = try await StatusConnection.exchange(session(.replaced(part)))
    }
}
