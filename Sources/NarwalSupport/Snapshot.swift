import Foundation

package typealias Object = [String: Any]

// JSON booleans bridge to NSNumber too. Never interpret false as zero seconds.
package func integer(_ value: Any?) -> Int? {
    let text: String
    if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
        text = number.stringValue
    } else if let string = value as? String {
        text = string
    } else {
        return nil
    }
    guard text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return Int(text)
}

private func switchValue(_ value: Any?) -> Bool? {
    if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
        return number.boolValue
    }
    switch integer(value) {
    case 0: return false
    case 1: return true
    default: return nil
    }
}

package func enabled(_ value: Any?) -> Bool {
    switchValue(value) == true
}

private func text(_ value: Any?) -> String? {
    guard let string = value as? String else { return nil }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

package struct Failure: Error {
    package let json: Object

    // Only local labels and HTTP status codes belong here, never a server message.
    package init(_ stage: String, _ reason: String, http: Int? = nil) {
        var fields: Object = ["stage": stage, "error": reason]
        if let http { fields["http_status"] = http }
        json = fields
    }
}

// Only the fields in the snapshot types can cross the reader's stdout pipe.
package struct Reading: Codable {
    // The manual replacement tool checks the button in-process. Keep it out
    // of the signed read-only reader's existing output.
    private enum CodingKeys: String, CodingKey { case name, guidance, type, itemType, used, total, progress }
    package let name, guidance: String?
    package let type, itemType, used, total: Int?
    package let progress: Bool?
    package private(set) var resetButton: Bool?

    package init(_ item: Object) {
        func field(_ snake: String, _ camel: String) -> Any? {
            if let value = item[snake], !(value is NSNull) { return value }
            return item[camel]
        }
        name = text(item["name"])
        used = integer(field("usage_duration", "usageDuration"))
        total = integer(field("total_duration", "totalDuration")).flatMap { $0 > 0 ? $0 : nil }
        progress = switchValue(field("progress_bar_switch", "progressBarSwitch"))
        resetButton = switchValue(field("reset_btn_switch", "resetBtnSwitch"))
        type = integer(item["type"])
        itemType = integer(field("item_type", "itemType"))
        guidance = text(item["subtitle"])
    }
}

package struct Snapshot: Codable {
    package let parts: [Reading]
    package let fetchedAt: Date

    package init(parts: [Reading], fetchedAt: Date) {
        self.parts = parts
        self.fetchedAt = fetchedAt
    }
}

// Keep MQTT metadata, credentials, device identifiers and arbitrary payloads inside the reader.
package struct LiveSnapshot: Codable {
    private enum Kind: String, Codable { case live }
    private let kind: Kind
    package let fetchedAt: Date
    package let batteryPercent: Float?
    package let charging, contact, task, idle: Int?
    package let paused: Bool?

    package init(fetchedAt: Date, batteryPercent: Float?, charging: Int?, contact: Int?,
                 task: Int?, idle: Int?, paused: Bool?) {
        self.kind = .live
        self.fetchedAt = fetchedAt
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.contact = contact
        self.task = task
        self.idle = idle
        self.paused = paused
    }
}

package struct TankSnapshot: Codable {
    private enum Kind: String, Codable { case tanks }
    private let kind: Kind
    package let fetchedAt: Date
    package let cleanWater, dirtyWater: Int32?

    package init(fetchedAt: Date, cleanWater: Int32?, dirtyWater: Int32?) {
        kind = .tanks
        self.fetchedAt = fetchedAt
        self.cleanWater = cleanWater
        self.dirtyWater = dirtyWater
    }
}

package struct ReminderSnapshot: Codable {
    private enum Kind: String, Codable { case reminders }
    private let kind: Kind
    package let fetchedAt: Date
    package let cleaning, replacement: [Int32]

    package init(fetchedAt: Date, cleaning: [Int32], replacement: [Int32]) {
        kind = .reminders
        self.fetchedAt = fetchedAt
        self.cleaning = cleaning
        self.replacement = replacement
    }
}

package struct SupplySnapshot: Codable {
    private enum Kind: String, Codable { case supplies }
    private let kind: Kind
    package let fetchedAt: Date
    package let stationBag, detergent, heavyDetergent: Int?
    package let stationBagHealth: Float?
    package let heavyDetergentPercent: Int?

    package init(fetchedAt: Date, stationBag: Int?, stationBagHealth: Float?,
                 detergent: Int?, heavyDetergent: Int?, heavyDetergentPercent: Int?) {
        kind = .supplies
        self.fetchedAt = fetchedAt
        self.stationBag = stationBag
        self.stationBagHealth = stationBagHealth.flatMap { (0...100).contains($0) ? $0 : nil }
        self.detergent = detergent
        self.heavyDetergent = heavyDetergent
        self.heavyDetergentPercent = heavyDetergentPercent
    }
}
