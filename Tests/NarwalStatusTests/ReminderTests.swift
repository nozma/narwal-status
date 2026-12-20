import XCTest
import NarwalSupport
@testable import NarwalReader
@testable import NarwalStatus

final class ReminderTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 0)

    private func reply(_ fields: [UInt8]) -> StatusExchange.Reply {
        let payload = [UInt8(10)] + variableLength(fields.count) + fields
        return .init(payload: payload[...], receivedAt: time)
    }

    private func report(_ reply: StatusExchange.Reply) throws -> Object {
        let value = try ReminderPayload.decode(reply)
        let wire = try JSONEncoder().encode(value)
        let result = try CLI.reminderReport(wire)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: CLI.line(result.json)) as? Object)
    }

    func testRepeatedReplacementWithoutCleaningField() throws {
        // The presence of consumableInfo matters even if either repeated field is omitted.
        let codes: [UInt8] = [3, 3]
        let value = try report(reply([18] + variableLength(codes.count) + codes))
        let expected: Object = [
            "status": "ok", "fetched_at": "1970-01-01T00:00:00Z",
            "cleaning": [Object](),
            "replacement": codes.map { ["code": Int($0), "name": "Anti-tangle side brush"] as Object }
        ]
        XCTAssertEqual(try CLI.line(value), try CLI.line(expected))
    }

    func testPackedAndUnpackedCodesKeepCategoryOrderAndDuplicates() throws {
        // Cleaning code 3 must never borrow the name of replacement code 3.
        let fields: [UInt8] = [10, 3, 3, 1, 3, 16, 1, 8, 20, 18, 2, 3, 2, 10, 1, 7, 16, 3]
        let value = try report(reply(fields))
        XCTAssertEqual(value["status"] as? String, "partial")
        let cleaning = try XCTUnwrap(value["cleaning"] as? [Object])
        let replacement = try XCTUnwrap(value["replacement"] as? [Object])
        XCTAssertEqual(cleaning.map { $0["code"] as? Int }, [3, 1, 3, 20, 7])
        XCTAssertTrue(cleaning.allSatisfy { $0["name"] is NSNull })
        XCTAssertEqual(replacement.map { $0["code"] as? Int }, [1, 3, 2, 3])
        XCTAssertTrue(replacement[0]["name"] is NSNull)
        XCTAssertTrue(replacement[2]["name"] is NSNull)
        XCTAssertEqual(replacement[1]["name"] as? String, "Anti-tangle side brush")
        XCTAssertEqual(replacement[3]["name"] as? String, "Anti-tangle side brush")
    }

    func testUnverifiedNumbersSurviveWithoutWeakeningManualResetChecks() throws {
        let minusOne = Array(repeating: UInt8(255), count: 9) + [1]
        for (code, bytes) in [(0, [UInt8(0)]), (259, variableLength(259)),
                              (Int(Int32.max), variableLength(Int(Int32.max))), (-1, minusOne)] {
            for tag: UInt8 in [8, 16] {
                let data = reply([tag] + bytes)
                let value = try report(data)
                XCTAssertEqual(value["status"] as? String, "partial")
                let list = try XCTUnwrap(value[tag == 8 ? "cleaning" : "replacement"] as? [Object])
                XCTAssertEqual(list.first?["code"] as? Int, code)
                XCTAssertTrue(list.first?["name"] is NSNull)
                XCTAssertThrowsError(try DueItems.decode(data))
            }
        }
    }

    func testValidEmptyListsAndInvalidRepliesAreDifferent() throws {
        for fields: [UInt8] in [[], [10, 0, 18, 0]] {
            let value = try report(reply(fields))
            XCTAssertEqual(value["status"] as? String, "ok")
            XCTAssertEqual((value["cleaning"] as? [Object])?.count, 0)
            XCTAssertEqual((value["replacement"] as? [Object])?.count, 0)
        }
        for bytes: [UInt8] in [[], [1, 0], [16, 0], [10, 0, 16, 1], [10, 0, 10, 0],
                               [10, 3, 18, 2, 3], [10, 2, 8, 128], [10, 2, 24, 1], [10, 1, 0]] {
            XCTAssertThrowsError(try report(.init(payload: bytes[...], receivedAt: time)))
        }
        XCTAssertThrowsError(try report(reply([16] + variableLength(Int(UInt32.max) + 4))))
        XCTAssertThrowsError(try report(reply([8] + Array(repeating: 255, count: 10))))
    }

    func testReaderBoundaryContainsOnlyTimestampAndBothLists() throws {
        let marker = UUID().uuidString
        let payload = [UInt8(1), UInt8(marker.utf8.count)] + marker.utf8 + [10, 2, 16, 3]
        let snapshot = try ReminderPayload.decode(.init(payload: payload[...], receivedAt: time))
        let data = try JSONEncoder().encode(snapshot)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        XCTAssertEqual(Set(fields.keys), ["kind", "fetchedAt", "cleaning", "replacement"])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(marker))
        for key in fields.keys {
            var partial = fields
            partial.removeValue(forKey: key)
            XCTAssertThrowsError(try CLI.reminderReport(CLI.line(partial)))
        }
        XCTAssertThrowsError(try CLI.liveReport(data))
        XCTAssertThrowsError(try CLI.supplyReport(data))
        XCTAssertThrowsError(try CLI.reminderReport(JSONEncoder().encode(Snapshot(parts: [], fetchedAt: time))))
    }

    func testReadOnlySessionSelectsOnlyReminderTopicAfterJPDiscovery() async throws {
        for appLogin in [false, true] {
            var paths = [String]()
            let cloud = Cloud { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                let result: Any
                switch paths.count {
                case 1:
                    XCTAssertEqual(url.host, appLogin ? "jp-app.narwaltech.com" : "jp-idass.narwaltech.com")
                    result = ["uuid": "owner", "token": "mock"]
                case 2: result = ["deviceInfoList": [["productId": "p", "deviceId": "d"]]]
                case 3:
                    XCTAssertEqual(url.query, "country=JP")
                    result = "mqtts://us-01.mqtt.narwaltech.com"
                default: throw URLError(.badURL)
                }
                return (try JSONSerialization.data(withJSONObject: ["code": 0, "result": result]), 200)
            }
            let account = Account(email: "test@example.invalid", password: "mock", robotName: "")
            let session = try await cloud.reminderSession(account, appLogin: appLogin)
            XCTAssertEqual(paths, ["/user-authentication-server/v2/login/loginByEmail",
                                   "/user-device-platform-server/device-info/getDeviceInfoList",
                                   "/iot-broker-discover/app/v1/broker/discover"])
            XCTAssertEqual(session.operation, .reminders)
            XCTAssertEqual(session.reply, "/p/d/consumable/get_consumable_info/response")
        }
    }
}
