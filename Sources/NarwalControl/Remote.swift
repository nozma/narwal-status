import Darwin
import Foundation
import NarwalReader
import NarwalSupport

// A separate allowlist, independent of new manual-only commands.
enum RemoteAction: String, CaseIterable {
    case start, stop, dock

    var motion: MotionAction {
        switch self {
        case .start: return .start
        case .stop: return .stop
        case .dock: return .dock
        }
    }
}

func requestID(_ value: String) throws -> UUID {
    guard let id = UUID(uuidString: value), id.uuidString.lowercased() == value.lowercased(),
          id.uuid.6 >> 4 == 4, id.uuid.8 >> 6 == 2 else { throw Failure("arguments", "usage_error") }
    return id
}

package enum RemoteRequest: Equatable {
    case preview
    case execute(String, UUID)

    package init(_ args: [String]) throws {
        if args == ["preview"] { self = .preview; return }
        guard args.count == 2, let action = RemoteAction(rawValue: args[0])
        else { throw Failure("arguments", "usage_error") }
        self = .execute(action.rawValue, try requestID(args[1]))
    }
}

// Dot and Muse share the same per-user lock and durable, single-use request IDs.
// Mark each UUID before any write. A timeout or process crash must not replay it.
final class RemoteLease {
    private var descriptor: Int32 = -1

    init(directory: URL, id: UUID?, now: Date = Date()) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw Failure("remote", "unsafe_directory")
        }
        descriptor = open(directory.appendingPathComponent("lock").path,
                          O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw Failure("remote", errno == EWOULDBLOCK ? "busy" : "lock_failed")
        }
        do {
            let markers = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
            for file in markers where UUID(uuidString: file.lastPathComponent) != nil {
                if let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   now.timeIntervalSince(created) > 86400 {
                    _ = unlink(file.path)
                }
            }
            guard let id else { return } // Lock only, no new request.
            let marker = open(directory.appendingPathComponent(id.uuidString).path,
                              O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard marker >= 0 else {
                throw Failure("remote", errno == EEXIST ? "duplicate_request" : "record_failed")
            }
            close(marker)
        } catch {
            release()
            throw error
        }
    }

    func release() {
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
    }
    deinit { release() }
}

package struct RemoteResult {
    package let json: Object
    package let code: Int32
}

extension RemoteRequest {
    package func perform() async throws -> RemoteResult {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return try await run(directory: support.appendingPathComponent("Narwal Status/requests"),
                             open: { try await ManualDevice.openNoninteractively() })
    }

    func run(directory: URL, open: () async throws -> MotionClient,
             wait: @escaping (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000_000) })
        async throws -> RemoteResult {
        switch self {
        case .preview:
            let state = try await open().current()
            let allowed = RemoteAction.allCases.filter { state.permits($0.motion) }.map(\.rawValue)
            return RemoteResult(json: ["outcome": "preview", "attempted": false,
                                       "fetched_at": ISO8601DateFormatter().string(from: state.live.fetchedAt),
                                       "activity": state.activity as Any, "allowed": allowed], code: 0)
        case .execute(let name, let id):
            guard let action = RemoteAction(rawValue: name) else { throw Failure("arguments", "usage_error") }
            let lease = try RemoteLease(directory: directory, id: id)
            defer { lease.release() }
            let robot = try await open()
            // Release after the exchange, before readback, so a stop need not wait
            // for all of start's observations. Every command takes its own fresh reading.
            let ctl = Controller(robot: robot, afterExchange: { lease.release() }, wait: wait)
            let result = await ctl.run(.single(action.motion))
            let reading = (result.json["observations"] as? [Object])?.last
            let receipt = (result.json["actions"] as? [Object])?.first
            return RemoteResult(json: [
                "command": name, "outcome": result.json["outcome"] as? String ?? "unverified",
                "attempted": receipt != nil, "result_code": receipt?["result_code"] ?? NSNull(),
                "activity": reading?["activity"] ?? NSNull(),
                "fetched_at": reading?["fetched_at"] ?? NSNull()
            ], code: result.exitCode)
        }
    }
}
