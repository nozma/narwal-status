import Foundation
import NarwalSupport

package enum Reader {
    package static func run() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            switch args {
            case ["setup"]:
                try Keychain.setup()
                print("キーチェーンに保存しました。通信はしていません。")
            case ["authorize"]:
                try Keychain.authorize()
                print("今回のアクセスを確認しました。次回の許可は check-access で確認できます。")
            case ["check-access"]:
                _ = try Keychain.read()
                print(#"{"authorized":true}"#)
            case ["fetch"], ["fetch-app"]:
                let account = try Keychain.read()
                let snapshot = try await Cloud(send: Cloud.request).fetch(account, appLogin: args == ["fetch-app"])
                FileHandle.standardOutput.write(try JSONEncoder().encode(snapshot))
            case ["reminders"], ["reminders-app"]:
                let account = try Keychain.read()
                let session = try await Cloud(send: Cloud.request).reminderSession(account, appLogin: args == ["reminders-app"])
                let snapshot = try await StatusConnection.fetchReminders(session)
                FileHandle.standardOutput.write(try JSONEncoder().encode(snapshot))
            case ["live"], ["live-app"], ["supplies"], ["supplies-app"], ["tanks"], ["tanks-app"]:
                let account = try Keychain.read()
                let appLogin = args[0].hasSuffix("-app")
                let session = try await Cloud(send: Cloud.request).liveSession(account, appLogin: appLogin)
                let data: Data
                switch args[0] {
                case "tanks", "tanks-app":
                    data = try await JSONEncoder().encode(StatusConnection.fetchTanks(session))
                case "supplies", "supplies-app":
                    data = try await JSONEncoder().encode(StatusConnection.fetchSupplies(session))
                default:
                    data = try await JSONEncoder().encode(StatusConnection.fetch(session))
                }
                FileHandle.standardOutput.write(data)
            default:
                throw Failure("arguments", "usage_error")
            }
        } catch {
            let failure = error as? Failure ?? Failure("reader", "unexpected_error")
            if let data = try? JSONSerialization.data(withJSONObject: failure.json, options: [.sortedKeys]) {
                FileHandle.standardError.write(data + Data([10]))
            }
            exit(1)
        }
    }
}
