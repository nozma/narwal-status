import NarwalSupport
import Darwin
import Foundation
import Security

struct Account: Codable {
    let email: String
    let password: String
    let robotName: String
}

enum Keychain {
    // Keep even the email and robot nickname out of searchable item attributes.
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "narwal-status",
         kSecAttrAccount as String: "jp"]
    }

    private static func hiddenInput(_ prompt: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        defer { _ = buffer.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let size = buffer.count
        guard isatty(STDIN_FILENO) == 1,
              readpassphrase(prompt, &buffer, size, RPP_REQUIRE_TTY) != nil,
              buffer[size - 2] == 0, let input = String(validatingUTF8: buffer)
        else { throw Failure("setup", "tty_input_failed") }
        return input
    }

    static func setup() throws {
        let name = try hiddenInput("所有する無印Z10のアプリ表示名（登録機器がその1台だけなら空欄可・非表示）: ")
        let email = try hiddenInput("Narwal 日本アカウントのメールアドレス（非表示）: ")
            .trimmingCharacters(in: .whitespaces)
        guard email.contains("@") else { throw Failure("setup", "invalid_email") }
        let password = try hiddenInput("Narwal のパスワード（非表示）: ")
        guard !password.isEmpty else { throw Failure("setup", "empty_password") }
        let data = try JSONEncoder().encode(Account(email: email, password: password, robotName: name))
        let value = [kSecValueData as String: data]
        var status = SecItemAdd(item.merging(value) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure("keychain", "write_failed") }
    }

    // SecItem targets the file-based login keychain here. Keep this synchronous
    // and single-threaded: the legacy UI setting is shared within this process.
    static func withoutInteraction<T>(
        get: (UnsafeMutablePointer<DarwinBoolean>) -> OSStatus = SecKeychainGetUserInteractionAllowed,
        set: (Bool) -> OSStatus = SecKeychainSetUserInteractionAllowed,
        _ operation: () throws -> T
    ) throws -> T {
        var previous: DarwinBoolean = false
        guard get(&previous) == errSecSuccess, set(false) == errSecSuccess else {
            throw Failure("keychain", "interaction_control_failed")
        }
        defer { _ = set(previous.boolValue) }
        return try operation()
    }

    static func read() throws -> Account {
        try withoutInteraction { try load() }
    }

    @discardableResult
    static func authorize() throws -> Account {
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else {
            throw Failure("keychain", "tty_required")
        }
        return try load()
    }

    private static func load() throws -> Account {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return try decode(status, result as? Data)
    }

    static func decode(_ status: OSStatus, _ value: Data?) throws -> Account {
        switch status {
        case errSecItemNotFound:
            throw Failure("keychain", "setup_required")
        case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled:
            throw Failure("keychain", "authorization_required")
        default: break
        }
        guard status == errSecSuccess, let data = value,
              let account = try? JSONDecoder().decode(Account.self, from: data),
              !account.email.isEmpty, !account.password.isEmpty
        else { throw Failure("keychain", "read_failed") }
        return account
    }
}
