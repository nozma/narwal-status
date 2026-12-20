import Foundation
import NarwalSupport

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Cloud {
    typealias Transport = (URLRequest) async throws -> (Data, Int)
    let send: Transport

    static func request(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (body, response) = try await session.data(for: request)
        return (body, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static let app = "https://jp-app.narwaltech.com"
    private static let idass = "https://jp-idass.narwaltech.com"

    private func read(_ stage: String, _ url: String, token: String? = nil,
                      body: [String: String]? = nil) async throws -> Any {
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "Auth-Token")
        if stage == "discovery" { request.setValue("JP", forHTTPHeaderField: "country_code") }
        request.httpMethod = body == nil ? "GET" : "POST"
        if let body { request.httpBody = try JSONEncoder().encode(body) }

        let (data, status): (Data, Int)
        do { (data, status) = try await send(request) }
        catch { throw Failure(stage, "connection_failed") }
        guard status == 200 else { throw Failure(stage, "http_error", http: status) }
        guard let response = try? JSONSerialization.jsonObject(with: data) as? Object
        else { throw Failure(stage, "unexpected_response") }
        guard integer(response["code"]) == 0 || integer(response["err_code"]) == 0 ||
                (response["success"] as? NSNumber) === kCFBooleanTrue
        else { throw Failure(stage, "api_error") }
        guard let result = response["result"], !(result is NSNull)
        else { throw Failure(stage, "missing_result") }
        return result
    }

    func loginAndSelect(_ account: Account, appLogin: Bool) async throws
        -> (token: String, uuid: String?, target: [String: String]) {
        let loginHost = appLogin ? Self.app : Self.idass
        let login = try await read("login", loginHost + "/user-authentication-server/v2/login/loginByEmail",
                                   body: ["email": account.email, "password": account.password])
        guard let user = login as? Object, let token = user["token"] as? String, !token.isEmpty,
              token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw Failure("login", "missing_token") }

        let devices = try await read("devices", Self.app + "/user-device-platform-server/device-info/getDeviceInfoList",
                                     token: token)
        guard let list = (devices as? Object)?["deviceInfoList"] as? [Object]
        else { throw Failure("devices", "unexpected_response") }
        return (token, user["uuid"] as? String, try Self.select(list, name: account.robotName))
    }

    func fetch(_ account: Account, appLogin: Bool = false) async throws -> Snapshot {
        let (token, _, target) = try await loginAndSelect(account, appLogin: appLogin)
        return try await snapshot(token: token, target: target)
    }

    func snapshot(token: String, target: [String: String]) async throws -> Snapshot {
        let result = try await read("consumables", Self.app + "/consumables-management-app-server/v3/consumables/list",
                                    token: token, body: target)
        guard let rows = result as? [Any] else { throw Failure("consumables", "unexpected_response") }
        return Snapshot(parts: rows.map { Reading($0 as? Object ?? [:]) }, fetchedAt: Date())
    }

    func liveSession(_ account: Account, appLogin: Bool = false) async throws -> StatusSession {
        try await readSession(account, appLogin: appLogin, operation: .live)
    }

    func reminderSession(_ account: Account, appLogin: Bool = false) async throws -> StatusSession {
        try await readSession(account, appLogin: appLogin, operation: .reminders)
    }

    private func readSession(_ account: Account, appLogin: Bool,
                             operation: StatusSession.Operation) async throws -> StatusSession {
        let (token, uuid, target) = try await loginAndSelect(account, appLogin: appLogin)
        let session = try StatusSession(token: token, uuid: uuid, target: target, operation: operation)
        try await verifyBroker(token: token)
        return session
    }

    func verifyBroker(token: String) async throws {
        let broker = try await read("discovery", Self.app + "/iot-broker-discover/app/v1/broker/discover?country=JP",
                                    token: token)
        // JP discovery currently returns this host. Never forward a token to a new endpoint automatically.
        let endpoint = "mqtts://" + StatusSession.host
        guard let address = broker as? String,
              ["", "/", ":8883", ":8883/"].contains(where: { address == endpoint + $0 })
        else { throw Failure("discovery", "unexpected_endpoint") }
    }

    private static func select(_ list: [Object], name: String) throws -> [String: String] {
        let matches = name.isEmpty ? list : list.filter { $0["robotName"] as? String == name }
        guard let device = matches.first else { throw Failure("devices", "no_match") }
        guard matches.count == 1 else { throw Failure("devices", "ambiguous_device") }
        guard !enabled(device["isShared"]), !enabled(device["isShare"]),
              device["isOwner"] == nil || enabled(device["isOwner"])
        else { throw Failure("devices", "ownership_not_confirmed") }
        func id(_ value: Any?) -> String? {
            if let text = value as? String, !text.isEmpty { return text }
            return integer(value).map(String.init)
        }
        guard let deviceID = id(device["deviceId"]), let productID = id(device["productId"])
        else { throw Failure("devices", "missing_id") }
        return ["deviceId": deviceID, "productId": productID]
    }
}
