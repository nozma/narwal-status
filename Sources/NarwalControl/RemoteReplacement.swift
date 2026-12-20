import CryptoKit
import Darwin
import Foundation
import NarwalReader
import NarwalSupport

protocol RemoteReplacementClient: ReplacementClient {
    func replacementBinding(_ request: UUID) throws -> Data
}
extension ManualDevice: RemoteReplacementClient {}

// Only the latest eligible preview per part can be used. The UUID identifies a
// request, not a user. Persist no credentials, robot IDs or raw measurements.
private struct PreviewRecord: Codable {
    let id: UUID
    let created: Date
    let digest: Data

    var expires: Date { created.addingTimeInterval(300) }
    func valid(at time: Date) -> Bool { created <= time && time < expires }

    static func fingerprint(_ id: UUID, _ part: ReplacementPart, _ client: RemoteReplacementClient,
                            _ reading: Inspection) throws -> Data {
        struct Baseline: Encodable {
            let robot: Data
            let target: String
            let code: UInt8
            let used, total: Int
            let others: [Int: Counters.Counter]
            let cleaning, replacement: [Int32]
        }
        let baseline = Baseline(robot: try client.replacementBinding(id), target: part.rawValue,
                                code: part.replacementCode, used: reading.counters.used,
                                total: reading.counters.total, others: reading.counters.others,
                                cleaning: reading.reminders.cleaning.sorted(),
                                replacement: reading.reminders.replacement.sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(baseline)))
    }
}

package struct RemoteReplacement {
    private let part: ReplacementPart
    private let resetID: UUID?

    package init(_ args: [String]) throws {
        guard args.count >= 2, let part = ReplacementPart(rawValue: args[1]) else {
            throw Failure("arguments", "usage_error")
        }
        self.part = part
        switch (args[0], args.count) {
        case ("replace-preview", 2): resetID = nil
        case ("replace-reset", 3): resetID = try requestID(args[2])
        default: throw Failure("arguments", "usage_error")
        }
    }

    package func perform() async throws -> RemoteResult {
        try await run(home: FileManager.default.homeDirectoryForCurrentUser,
                      open: { try await ManualDevice.openNoninteractively() })
    }

    func run(home: URL, open: () async throws -> RemoteReplacementClient,
             now: () -> Date = Date.init,
             wait: () async throws -> Void = { try await Task.sleep(nanoseconds: 3_000_000_000) })
        async throws -> RemoteResult {
        let directory = home.appendingPathComponent("Library/Application Support/Narwal Status/requests")
        let file = directory.appendingPathComponent("preview-" + part.rawValue)
        let lock = try Replacement.acquireLock(home: home)
        defer { close(lock) }

        guard let id = resetID else {
            // Preview makes no device changes and does not hold up motion during network reads.
            let client = try await open()
            let service = Replacement(client: client)
            let reading = try await service.inspect(part)
            let lease = try RemoteLease(directory: directory, id: nil)
            defer { lease.release() }
            var report = service.report(part, reading)
            report["outcome"] = "preview"
            report["preview_id"] = NSNull()
            report["expires_at"] = NSNull()
            if reading.block == nil {
                let id = UUID()
                let record = PreviewRecord(id: id, created: now(),
                                           digest: try PreviewRecord.fingerprint(id, part, client, reading))
                try JSONEncoder().encode(record).write(to: file, options: .atomic)
                report["preview_id"] = id.uuidString.lowercased()
                report["expires_at"] = ISO8601DateFormatter().string(from: record.expires)
            } else if unlink(file.path) != 0 && errno != ENOENT {
                throw Failure("remote", "record_failed")
            }
            return RemoteResult(json: report, code: 0)
        }

        // Consume the request before login. A failed or uncertain attempt cannot be retried.
        let lease = try RemoteLease(directory: directory, id: id)
        defer { lease.release() }
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(PreviewRecord.self, from: data),
              record.id == id else { throw Failure("remote", "preview_required") }
        try FileManager.default.removeItem(at: file)
        guard record.valid(at: now()) else { throw Failure("remote", "preview_expired") }
        lease.release()
        // Leave stop available during login and slow reads. Serialize motion
        // only from the final dock check until the replacement exchange ends.
        var motionLock: RemoteLease?
        defer { motionLock?.release() }
        let client = try await open()
        let service = Replacement(client: client)
        let fresh = try await service.inspect(part) {
            motionLock = try RemoteLease(directory: directory, id: nil)
        }
        let digest = try PreviewRecord.fingerprint(id, part, client, fresh)
        guard record.valid(at: now()) else { throw Failure("remote", "preview_expired") }
        guard fresh.block == nil, digest == record.digest else {
            var report = service.report(part, fresh)
            report["outcome"] = "blocked"
            report["eligible"] = false
            report["block_reason"] = fresh.block ?? "state_changed"
            return RemoteResult(json: report, code: 1)
        }
        let result = try await service.send(part, before: fresh, wait: wait) { motionLock?.release() }
        return RemoteResult(json: result.json, code: result.exitCode)
    }
}
