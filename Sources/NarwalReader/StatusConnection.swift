import Foundation
import NarwalSupport
import Network
import Security

// All state after start() is confined to one serial queue. One connection, one
// request and one bounded wait, including when the robot is offline.
final class StatusConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.narwal-status.live")
    private let link: NWConnection
    private let session: StatusSession
    private var exchange: StatusExchange
    private var packets = MQTTPackets()
    private var started = false
    private var closing = false
    private var continuation: CheckedContinuation<StatusExchange.Reply, Error>?

    private init(_ session: StatusSession) {
        self.session = session
        exchange = StatusExchange(session)
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // Default system trust and host verification, no custom certificates.
        link = NWConnection(host: NWEndpoint.Host(StatusSession.host), port: 8883,
                            using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
    }

    private static func baseStatus(_ session: StatusSession) async throws -> StatusExchange.Reply {
        guard session.operation == .live else { throw Failure("mqtt", "unexpected_operation") }
        return try await exchange(session)
    }

    static func fetch(_ session: StatusSession) async throws -> LiveSnapshot {
        let reply = try await baseStatus(session)
        return try StatusPayload.decode(reply.payload, receivedAt: reply.receivedAt)
    }

    static func fetchSupplies(_ session: StatusSession) async throws -> SupplySnapshot {
        let reply = try await baseStatus(session)
        return try StatusPayload.decodeSupplies(reply.payload, receivedAt: reply.receivedAt)
    }

    static func fetchTanks(_ session: StatusSession) async throws -> TankSnapshot {
        let reply = try await baseStatus(session)
        return try StatusPayload.decodeTanks(reply.payload, receivedAt: reply.receivedAt)
    }

    static func fetchReminders(_ session: StatusSession) async throws -> ReminderSnapshot {
        guard session.operation == .reminders else { throw Failure("mqtt", "unexpected_operation") }
        return try await ReminderPayload.decode(exchange(session))
    }

    static func exchange(_ session: StatusSession, timeout: Int = 25) async throws -> StatusExchange.Reply {
        try await withCheckedThrowingContinuation { continuation in
            StatusConnection(session).start(continuation, timeout: timeout)
        }
    }

    private func start(_ continuation: CheckedContinuation<StatusExchange.Reply, Error>, timeout: Int) {
        self.continuation = continuation
        link.stateUpdateHandler = { state in
            guard !self.closing else { return }
            switch state {
            case .ready where !self.started:
                self.started = true
                self.send(self.session.connect())
                self.receive()
            case .waiting(_), .failed(_):
                self.finish(.failure(Failure("mqtt", "connection_failed")))
            default: break
            }
        }
        queue.asyncAfter(deadline: .now() + .seconds(timeout)) { [weak self] in
            self?.finish(.failure(Failure("mqtt", "timeout")))
        }
        link.start(queue: queue)
    }

    private func send(_ bytes: [UInt8]) {
        link.send(content: Data(bytes), completion: .contentProcessed { error in
            if error != nil { self.finish(.failure(Failure("mqtt", "send_failed"))) }
        })
    }

    private func receive() {
        link.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
            guard !self.closing else { return }
            if let data { self.packets.append(data) }
            do {
                while let (type, body) = try self.packets.next() {
                    switch try self.exchange.receive(type, body) {
                    case .ignore: continue
                    case .send(let packet): self.send(packet)
                    case .received(let status):
                        self.finish(.success(status))
                        return
                    }
                }
            } catch {
                self.finish(.failure(error))
                return
            }
            if complete || error != nil {
                self.finish(.failure(Failure("mqtt", "connection_closed")))
            } else {
                self.receive()
            }
        }
    }

    private func finish(_ result: Result<StatusExchange.Reply, Error>) {
        guard !closing else { return }
        closing = true
        guard exchange.connected else { close(result); return }
        link.send(content: Data([0xe0, 0]), completion: .contentProcessed { _ in self.close(result) })
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.close(result) }
    }

    private func close(_ result: Result<StatusExchange.Reply, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        link.stateUpdateHandler = nil
        link.cancel()
        continuation.resume(with: result)
    }
}
