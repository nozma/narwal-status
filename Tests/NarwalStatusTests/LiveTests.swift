import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalStatus

final class LiveTests: XCTestCase {
    private let account = Account(email: "mock@example.invalid", password: UUID().uuidString, robotName: "")
    private let token = UUID().uuidString
    private let target = ["deviceId": "unit", "productId": "model"]
    private let time = Date(timeIntervalSince1970: 0)

    func testJapanDiscoveryWithoutConsumablesAndWithNoRedirectTargets() async throws {
        let allowed = "mqtts://us-01.mqtt.narwaltech.com"
        for address in [allowed, allowed + ":8883/", "mqtt://us-01.mqtt.narwaltech.com",
                        allowed + ".invalid", allowed + "@other.invalid", allowed + "?a=b",
                        allowed + ":1234", "mqtts://other.invalid/"] {
            var calls = 0
            let cloud = Cloud { [self] request in
                calls += 1
                let result: Any
                switch calls {
                case 1:
                    XCTAssertEqual(request.url?.host, "jp-idass.narwaltech.com")
                    result = ["token": token, "uuid": "owner"]
                case 2:
                    XCTAssertEqual(request.url?.path, "/user-device-platform-server/device-info/getDeviceInfoList")
                    result = ["deviceInfoList": [target]]
                case 3:
                    XCTAssertEqual(request.url?.absoluteString,
                                   "https://jp-app.narwaltech.com/iot-broker-discover/app/v1/broker/discover?country=JP")
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "country_code"), "JP")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Auth-Token"), token)
                    XCTAssertNil(request.httpBody)
                    result = address
                default: XCTFail("Unexpected call"); throw URLError(.cancelled)
                }
                return (try JSONSerialization.data(withJSONObject: ["code": 0, "result": result]), 200)
            }
            do {
                let prepared = try await cloud.liveSession(account)
                XCTAssertTrue(address == allowed || address == allowed + ":8883/")
                XCTAssertEqual(prepared.reply, "/model/unit/status/get_device_base_status/response")
            } catch let error as Failure {
                XCTAssertNotEqual(address, allowed)
                XCTAssertNotEqual(address, allowed + ":8883/")
                XCTAssertEqual(error.json["error"] as? String, "unexpected_endpoint")
                let line = String(decoding: try CLI.line(error.json), as: UTF8.self)
                for value in [token, account.email, account.password, address] { XCTAssertFalse(line.contains(value)) }
            }
            XCTAssertEqual(calls, 3)
        }
    }

    func testSharedAmbiguousOrUnsafeTargetsNeverReachDiscovery() async throws {
        for devices in [[target, target], [target.merging(["isShared": "1"]) { _, b in b }],
                        [["deviceId": "bad/+", "productId": "model"]]] {
            var calls = 0
            let cloud = Cloud { [self] _ in
                calls += 1
                let result: Object = calls == 1 ? ["uuid": "owner", "token": token] : ["deviceInfoList": devices]
                return (try JSONSerialization.data(withJSONObject: ["code": 0, "result": result]), 200)
            }
            do {
                _ = try await cloud.liveSession(account)
                XCTFail("Invalid selection")
            } catch let error as Failure {
                XCTAssertEqual(error.json["stage"] as? String, "devices")
            }
            XCTAssertEqual(calls, 2)
        }
        for id in ["", "#", "+", "p/d", "a b", "bad\n", String(repeating: "a", count: 129)] {
            XCTAssertThrowsError(try StatusSession(token: token, uuid: id, target: target))
            XCTAssertThrowsError(try StatusSession(token: token, uuid: "owner", target: ["deviceId": "d", "productId": id]))
        }
        XCTAssertThrowsError(try StatusSession(token: String(repeating: "a", count: 65536), uuid: "u", target: target))
        let body = Data(#"{"uuid":"owner"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        XCTAssertNoThrow(try StatusSession(token: "a." + body + ".b", uuid: nil, target: target))
    }

    private func report(_ base: [UInt8]) throws -> Object {
        let bytes: [UInt8] = [1, 0, 8, 1, 18, UInt8(base.count)] + base
        let value = try StatusPayload.decode(bytes[...], receivedAt: time)
        let wire = try JSONEncoder().encode(value)
        let result = try CLI.liveReport(wire)
        let json = try CLI.line(result.json)
        XCTAssertEqual(result.hasValues, result.json["status"] as? String != "no_data")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
    }

    func testIndependentBatteryChargeDockAndIdleWithoutPauseDefault() throws {
        let battery: Float = 43.5
        let bytes = withUnsafeBytes(of: battery.bitPattern.littleEndian) { Array($0) }
        let base: [UInt8] = [21] + bytes + [26, 4, 8, 1, 24, 6, 88, 2, 248, 2, 3]
        let value = try report(base)
        XCTAssertEqual(value["battery_percent"] as? Float, battery)
        XCTAssertEqual(value["task"] as? String, "idle")
        XCTAssertEqual(value["station_contact"] as? String, "docked")
        XCTAssertEqual(value["charging_status"] as? String, "not_charging")
        XCTAssertEqual(value["idle_status"] as? String, "low_power_in_station")
        XCTAssertTrue(value["paused"] is NSNull)
        XCTAssertEqual(value["status"] as? String, "ok")
        XCTAssertEqual(value["fetched_at"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual(value.count, 8)
    }

    func testMaximumBatteryDoesNotImplyChargingOrContact() throws {
        let bytes = withUnsafeBytes(of: Float(100).bitPattern.littleEndian) { Array($0) }
        let value = try report([21] + bytes)
        XCTAssertEqual(value["battery_percent"] as? Float, 100)
        XCTAssertTrue(value["charging_status"] is NSNull)
        XCTAssertTrue(value["station_contact"] is NSNull)
    }

    func testMissingUnknownInvalidAndExplicitZeroAreDistinct() throws {
        for battery in [Float.nan, .infinity, -1, 101] {
            let bytes = withUnsafeBytes(of: battery.bitPattern.littleEndian) { Array($0) }
            let json = try report([21] + bytes + [26, 3, 8, 255, 1] + [88, 0, 248, 2, 99])
            XCTAssertEqual(json["status"] as? String, "no_data")
            for key in ["battery_percent", "charging_status", "station_contact", "task", "idle_status", "paused"] {
                XCTAssertTrue(json[key] is NSNull)
            }
        }
        let zero = try report([21, 0, 0, 0, 0])
        XCTAssertEqual(zero["battery_percent"] as? Int, 0)
        XCTAssertTrue(zero["charging_status"] is NSNull)
        XCTAssertEqual(zero["status"] as? String, "partial")
        XCTAssertEqual(try report([])["status"] as? String, "no_data")
        for flag: UInt8 in [0, 1, 2] {
            let json = try report([26, 6, 8, 2, 16, flag, 24, 1, 248, 2, 1])
            XCTAssertEqual(json["task"] as? String, "vacuuming")
            XCTAssertEqual(json["charging_status"] as? String, "charging")
            XCTAssertTrue(json["idle_status"] is NSNull)
            XCTAssertEqual(json["paused"] as? Bool, flag < 2 ? (flag == 1) : nil)
        }
    }

    func testUnexpectedReaderOrPayloadDataNeverPassesThrough() throws {
        XCTAssertThrowsError(try CLI.liveReport(JSONEncoder().encode(Snapshot(parts: [], fetchedAt: time))))
        for bytes: [UInt8] in [[], [1, 200], [8, 1], [8, 2, 18, 0], [8, 1, 18, 5, 21],
                               [8, 1, 18, 1, 21], [8, 1, 18, 1, 0], [8, 1, 18, 1, 15],
                               [8] + Array(repeating: 255, count: 10)] {
            XCTAssertThrowsError(try StatusPayload.decode(bytes[...], receivedAt: time))
        }
        let unknown: [UInt8] = [34, UInt8(token.utf8.count)] + token.utf8
        let bytes: [UInt8] = [8, 1, 18, UInt8(unknown.count + 2), 88, 2] + unknown
        let snapshot = try StatusPayload.decode(bytes[...], receivedAt: time)
        let wire = try JSONEncoder().encode(snapshot)
        let output = try CLI.line(CLI.liveReport(wire).json)
        for data in [wire, output] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(token))
        }
    }
}
