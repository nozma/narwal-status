import XCTest
import NarwalSupport
@testable import NarwalReader

final class MQTTTests: XCTestCase {
    private let query = "/model/unit/status/get_device_base_status"
    private let token = String(repeating: "t", count: 300)
    private let connack: ArraySlice<UInt8> = [0, 0, 0]
    private let suback: ArraySlice<UInt8> = [0, 1, 0, 0]

    private func session() throws -> StatusSession {
        try StatusSession(token: token, uuid: "u", target: ["productId": "model", "deviceId": "unit"])
    }

    private func packet(_ type: UInt8, _ data: [UInt8]) throws -> ByteCursor {
        var packets = MQTTPackets()
        packets.append(Data(data))
        let (header, content) = try XCTUnwrap(packets.next())
        XCTAssertEqual(header, type)
        XCTAssertNil(try packets.next())
        return ByteCursor(content)
    }

    func testExactlyOneReadOnlyRequestAndOneExactResponseTopic() throws {
        let s = try session()
        var exchange = StatusExchange(s)
        var login = try packet(0x10, s.connect())
        XCTAssertEqual(try login.take(11), [0, 4, 77, 81, 84, 84, 5, 194, 0, 45, 0])
        XCTAssertTrue(try login.binary().starts(with: "app_u_".utf8))
        XCTAssertEqual(String(decoding: try login.binary(), as: UTF8.self), "u")
        XCTAssertEqual(String(decoding: try login.binary(), as: UTF8.self), token)
        XCTAssertTrue(login.bytes.isEmpty)
        guard case .send(let subscription) = try exchange.receive(0x20, connack) else { return XCTFail() }
        var sub = try packet(0x82, subscription)
        XCTAssertEqual(try sub.take(3), [0, 1, 0])
        XCTAssertEqual(String(decoding: try sub.binary(), as: UTF8.self), query + "/response")
        XCTAssertEqual(sub.bytes, [0x20])
        guard case .send(let request) = try exchange.receive(0x90, suback) else { return XCTFail() }
        var get = try packet(0x30, request)
        XCTAssertEqual(String(decoding: try get.binary(), as: UTF8.self), query)
        var props = ByteCursor(try get.block())
        XCTAssertEqual(try props.byte(), 8)
        XCTAssertEqual(String(decoding: try props.binary(), as: UTF8.self), query + "/response")
        XCTAssertEqual(try props.byte(), 9)
        XCTAssertEqual(try props.binary(), s.correlation[...])
        XCTAssertNotEqual(s.correlation, try session().correlation)
        XCTAssertTrue(props.bytes.isEmpty)
        XCTAssertEqual(get.bytes, [1, 6, 10, 1, 117, 18, 1, 117]) // header only, no command body
        XCTAssertThrowsError(try exchange.receive(0x90, suback))
    }

    func testOnlyMatchedFreshReplyCompletesExchange() throws {
        let s = try session()
        var exchange = StatusExchange(s)
        func publish(_ topic: String, _ id: [UInt8]?) -> ArraySlice<UInt8> {
            let props: [UInt8] = id.map { [9, 0, UInt8($0.count)] + $0 } ?? []
            var bytes: [UInt8] = [0, UInt8(topic.utf8.count)] + topic.utf8
            bytes += [UInt8(props.count)] + props
            bytes += [1, 0, 8, 1, 18, 2, 88, 2]
            return bytes[...]
        }
        let good = publish(s.reply, s.correlation)
        _ = try exchange.receive(0x20, connack)
        guard case .ignore = try exchange.receive(0x30, good) else { return XCTFail() }
        _ = try exchange.receive(0x90, suback)
        guard case .ignore = try exchange.receive(0x31, good) else { return XCTFail() }
        for other in [publish(s.reply, nil), publish(s.reply, [1]), publish(s.reply + "x", s.correlation)] {
            guard case .ignore = try exchange.receive(0x30, other) else { return XCTFail() }
        }
        let time = Date(timeIntervalSince1970: 123)
        guard case .received(let reply) = try exchange.receive(0x30, good, now: time) else { return XCTFail() }
        let reading = try StatusPayload.decode(reply.payload, receivedAt: reply.receivedAt)
        XCTAssertEqual(reading.contact, 2)
        XCTAssertEqual(reading.fetchedAt, time)
        XCTAssertThrowsError(try exchange.receive(0x30, good))
    }

    func testDenialsAndUnexpectedAcknowledgementsStopBeforePublish() throws {
        var exchange = StatusExchange(try session())
        XCTAssertThrowsError(try exchange.receive(0x90, suback))
        XCTAssertThrowsError(try exchange.receive(0x20, [0, 135, 0]))
        XCTAssertFalse(exchange.connected)
        _ = try exchange.receive(0x20, connack)
        XCTAssertThrowsError(try exchange.receive(0x20, connack))
        XCTAssertThrowsError(try exchange.receive(0x90, [0, 2, 0, 0]))
        XCTAssertThrowsError(try exchange.receive(0x90, [0, 1, 0, 135]))
        XCTAssertThrowsError(try exchange.receive(0xe0, []))
    }

    func testFragmentationCoalescingAndLengthBounds() throws {
        var packets = MQTTPackets()
        packets.append(Data([0x30, 0x80]))
        XCTAssertNil(try packets.next())
        packets.append(Data([1, 0]))
        XCTAssertNil(try packets.next())
        packets.append(Data(Array(repeating: 0, count: 127) + [0xe0, 0]))
        XCTAssertEqual(try packets.next()?.1.count, 128)
        XCTAssertEqual(try packets.next()?.0, 0xe0)
        XCTAssertNil(try packets.next())
        for length: [UInt8] in [[128, 128, 128, 128], [129, 128, 8]] {
            packets = MQTTPackets()
            packets.append(Data([0x30] + length))
            XCTAssertThrowsError(try packets.next())
        }
    }
}
