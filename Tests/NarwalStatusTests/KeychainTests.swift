import Security
import XCTest
@testable import NarwalReader
import NarwalSupport

final class KeychainTests: XCTestCase {
    func testUIIsDisabledDuringReadAndPreviousStateRestoredOnSuccessAndError() throws {
        for initial in [true, false] {
            var changes = [Bool]()
            let get: (UnsafeMutablePointer<DarwinBoolean>) -> OSStatus = {
                $0.pointee = DarwinBoolean(initial)
                return errSecSuccess
            }
            let set: (Bool) -> OSStatus = {
                changes.append($0)
                return errSecSuccess
            }
            let value = try Keychain.withoutInteraction(get: get, set: set) {
                XCTAssertEqual(changes, [false])
                return 42
            }
            XCTAssertEqual(value, 42)
            XCTAssertEqual(changes, [false, initial])
            changes.removeAll()
            XCTAssertThrowsError(try Keychain.withoutInteraction(get: get, set: set) {
                XCTAssertEqual(changes, [false])
                throw Failure("keychain", "test")
            })
            XCTAssertEqual(changes, [false, initial])
        }
    }

    func testInteractionControlFailureNeverReads() {
        for failedGet in [true, false] {
            let get: (UnsafeMutablePointer<DarwinBoolean>) -> OSStatus = { _ in
                failedGet ? errSecNotAvailable : errSecSuccess
            }
            XCTAssertThrowsError(try Keychain.withoutInteraction(get: get, set: { _ in errSecNotAvailable }) {
                XCTFail("Must not try to read with UI enabled")
            }) { error in
                XCTAssertEqual((error as? Failure)?.json["error"] as? String, "interaction_control_failed")
            }
        }
    }

    func testKeychainFailuresAreDistinctAndNeverDiscloseData() throws {
        let value = Data(UUID().uuidString.utf8)
        let cases: [(OSStatus, String)] = [
            (errSecInteractionNotAllowed, "authorization_required"),
            (errSecInteractionRequired, "authorization_required"),
            (errSecAuthFailed, "authorization_required"),
            (errSecUserCanceled, "authorization_required"),
            (errSecItemNotFound, "setup_required"),
            (errSecNotAvailable, "read_failed"),
            (errSecSuccess, "read_failed")
        ]
        for (status, expected) in cases {
            XCTAssertThrowsError(try Keychain.decode(status, value)) { error in
                let json = (error as? Failure)?.json as? [String: String]
                XCTAssertEqual(json, ["stage": "keychain", "error": expected])
            }
        }
        let data = try JSONEncoder().encode(Account(email: "test@example.invalid",
                                                    password: UUID().uuidString, robotName: "test"))
        XCTAssertEqual(try Keychain.decode(errSecSuccess, data).robotName, "test")
    }
}
