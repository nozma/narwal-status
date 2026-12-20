import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalStatus

final class CloudTests: XCTestCase {
    private let account = Account(email: "mock@example.invalid", password: UUID().uuidString, robotName: "")
    private let token = UUID().uuidString
    private let device: Object = ["robotName": "対象", "deviceId": "unit", "productId": "model"]

    private func reply(_ json: Object) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: json), 200)
    }

    private func expectFailure(_ cloud: Cloud, stage: String, reason: String,
                               account: Account? = nil, appLogin: Bool = false) async throws {
        do {
            _ = try await cloud.fetch(account ?? self.account, appLogin: appLogin)
            XCTFail("Unexpected success")
        } catch let failure as Failure {
            XCTAssertEqual(failure.json["stage"] as? String, stage)
            XCTAssertEqual(failure.json["error"] as? String, reason)
            let line = String(decoding: try CLI.line(failure.json), as: UTF8.self)
            for secret in [token, self.account.email, self.account.password] {
                XCTAssertFalse(line.contains(secret))
            }
        }
    }

    func testOnlyJapanLoginDeviceListAndOneConsumablesRead() async throws {
        var requests = [URLRequest]()
        let selected = Account(email: account.email, password: account.password, robotName: "対象")
        let cloud = Cloud { [self] request in
            requests.append(request)
            let header = request.value(forHTTPHeaderField: "Auth-Token")
            let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: String] }
            switch requests.count {
            case 1:
                XCTAssertNil(header)
                XCTAssertEqual(body, ["email": account.email, "password": account.password])
                return try reply(["code": 0, "result": ["token": token]])
            case 2:
                XCTAssertEqual(header, token)
                XCTAssertNil(request.httpBody)
                let other = ["robotName": "別の機器", "deviceId": "other", "productId": "other"]
                return try reply(["success": true, "result": ["deviceInfoList": [other, device]]])
            case 3:
                XCTAssertEqual(header, token)
                XCTAssertEqual(body, ["deviceId": "unit", "productId": "model"])
                let row: Object = ["name": "ブラシ", "usageDuration": 60, "totalDuration": 120,
                                   "type": 3, "itemType": 2, "progressBarSwitch": true, "ignored": token]
                let tray: Object = ["name": "清掃トレイ", "usage_duration": 120, "total_duration": 120,
                                    "type": 104, "item_type": 1, "progress_bar_switch": 0]
                let note = ["name": "洗浄液", "subtitle": "Replace regularly.", "mall_link": token]
                return try reply(["err_code": 0, "result": [row, tray, note]])
            default:
                XCTFail("Extra request")
                throw URLError(.cancelled)
            }
        }
        let snapshot = try await cloud.fetch(selected)
        let wire = try JSONEncoder().encode(snapshot)
        let report = try CLI.report(wire)
        XCTAssertEqual(requests.compactMap(\.httpMethod), ["POST", "GET", "POST"])
        XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }, [
            "https://jp-idass.narwaltech.com/user-authentication-server/v2/login/loginByEmail",
            "https://jp-app.narwaltech.com/user-device-platform-server/device-info/getDeviceInfoList",
            "https://jp-app.narwaltech.com/consumables-management-app-server/v3/consumables/list"
        ])
        XCTAssertEqual(report.parts.map(\.remaining), [60, nil, nil])
        XCTAssertEqual(report.parts.map { $0.maintenance.kind }, [.replacement, .cleaning, .guidance])
        XCTAssertEqual(report.json["status"] as? String, "partial")
        let line = String(decoding: try CLI.line(report.json), as: UTF8.self)
        for secret in [token, selected.email, selected.password, selected.robotName, "deviceId", "productId"] {
            XCTAssertFalse(line.contains(secret))
            XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains(secret))
        }
    }

    func testNoReadForMissingAmbiguousOrSharedDevices() async throws {
        let cases: [([Object], String, String)] = [
            ([], "", "no_match"), ([device], "別の機器", "no_match"),
            ([device, device], "", "ambiguous_device"), ([device, device], "対象", "ambiguous_device"),
            ([["deviceId": "only"]], "", "missing_id"),
            ([["isShared": true]], "", "ownership_not_confirmed"),
            ([["isOwner": false]], "", "ownership_not_confirmed")
        ]
        for (list, name, error) in cases {
            var count = 0
            let cloud = Cloud { [self] _ in
                count += 1
                if count == 1 { return try reply(["code": 0, "result": ["token": token]]) }
                return try reply(["code": 0, "result": ["deviceInfoList": list]])
            }
            try await expectFailure(cloud, stage: "devices", reason: error,
                                    account: Account(email: account.email, password: account.password, robotName: name))
            XCTAssertEqual(count, 2)
        }
    }

    func testNonSnapshotDataCannotBePassedThroughByCLI() {
        let response = Data(#"{"token":"redacted","result":[]}"#.utf8)
        XCTAssertThrowsError(try CLI.report(response)) { error in
            let failure = (error as? Failure)?.json as? [String: String]
            XCTAssertEqual(failure, ["stage": "reader", "error": "unexpected_response"])
        }
    }

    func testRejectsOtherExecutablesBeforeRunningThem() {
        let other = URL(fileURLWithPath: "/usr/bin/true")
        XCTAssertThrowsError(try CLI.signer(other, identifier: "local.narwal-status.reader")) { error in
            let failure = (error as? Failure)?.json as? [String: String]
            XCTAssertEqual(failure, ["stage": "signature", "error": "signed_install_required"])
        }
    }

    func testLoginErrorsNeverRetryOrEchoResponse() async throws {
        let cases: [((Data, Int), String)] = [
            ((Data(token.utf8), 307), "http_error"), ((Data(account.email.utf8), 401), "http_error"),
            ((Data(account.password.utf8), 200), "unexpected_response"),
            (try reply(["code": 42, "msg": token]), "api_error"),
            (try reply(["code": false, "result": ["token": token]]), "api_error"),
            (try reply(["code": 0, "result": ["msg": account.password]]), "missing_token"),
            (try reply(["code": 0, "result": ["token": "bad\r\nheader"]]), "missing_token")
        ]
        for (response, reason) in cases {
            var count = 0
            let cloud = Cloud { _ in count += 1; return response }
            try await expectFailure(cloud, stage: "login", reason: reason)
            XCTAssertEqual(count, 1)
        }
    }

    func testExplicitAppLoginAndNetworkFailure() async throws {
        let cloud = Cloud { [self] request in
            XCTAssertEqual(request.url?.host, "jp-app.narwaltech.com")
            throw NSError(domain: token, code: 0, userInfo: [NSLocalizedDescriptionKey: account.email])
        }
        try await expectFailure(cloud, stage: "login", reason: "connection_failed", appLogin: true)
    }

    func testSingleDeviceWithUnexpectedConsumablesFormat() async throws {
        var count = 0
        let cloud = Cloud { [self] _ in
            count += 1
            switch count {
            case 1: return try reply(["code": 0, "result": ["token": token]])
            case 2: return try reply(["code": 0, "result": ["deviceInfoList": [device]]])
            default: return try reply(["code": 0, "result": ["unknown": token]])
            }
        }
        try await expectFailure(cloud, stage: "consumables", reason: "unexpected_response")
        XCTAssertEqual(count, 3)
    }
}
