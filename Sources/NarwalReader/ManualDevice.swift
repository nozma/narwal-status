import CryptoKit
import Foundation
import NarwalSupport

// Pin each command's reads and writes to the same selected device.
// Credentials and device identifiers stay inside this process.
package struct ManualDevice {
    private let cloud: Cloud
    private let token: String
    private let uuid: String?
    private let target: [String: String]

    package static func open() async throws -> Self {
        try await connect(cloud: Cloud(send: Cloud.request), account: Keychain.authorize())
    }

    package static func openNoninteractively() async throws -> Self {
        try await connect(cloud: Cloud(send: Cloud.request), account: Keychain.read())
    }

    package static func checkRemoteAccess(interactive: Bool) throws {
        if interactive { _ = try Keychain.authorize() }
        else { _ = try Keychain.read() }
    }

    static func connect(cloud: Cloud, account: Account) async throws -> Self {
        let (token, uuid, target) = try await cloud.loginAndSelect(account, appLogin: false)
        let device = Self(cloud: cloud, token: token, uuid: uuid, target: target)
        _ = try device.session(.live)
        try await cloud.verifyBroker(token: token)
        return device
    }

    func session(_ operation: StatusSession.Operation) throws -> StatusSession {
        try StatusSession(token: token, uuid: uuid, target: target, operation: operation)
    }

    package func parts() async throws -> Snapshot {
        try await cloud.snapshot(token: token, target: target)
    }

    // Compare the selected physical device across calls without exporting its IDs.
    package func replacementBinding(_ request: UUID) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: Data(request.uuidString.utf8) + (try encoder.encode(target))))
    }
}
