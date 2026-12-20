import Foundation
import NarwalSupport

@main
enum CLI {
    static func line(_ object: Object) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(10)
        return data
    }

    static func report(_ data: Data) throws -> Report {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            throw Failure("reader", "unexpected_response")
        }
        return Report(parts: snapshot.parts.map(Part.init), fetchedAt: snapshot.fetchedAt)
    }

    static func liveReport(_ data: Data) throws -> LiveReport {
        guard let snapshot = try? JSONDecoder().decode(LiveSnapshot.self, from: data) else {
            throw Failure("reader", "unexpected_response")
        }
        return LiveReport(snapshot)
    }

    static func tankReport(_ data: Data) throws -> TankReport {
        guard let snapshot = try? JSONDecoder().decode(TankSnapshot.self, from: data) else {
            throw Failure("reader", "unexpected_response")
        }
        return TankReport(snapshot)
    }

    static func supplyReport(_ data: Data) throws -> SupplyReport {
        guard let snapshot = try? JSONDecoder().decode(SupplySnapshot.self, from: data) else {
            throw Failure("reader", "unexpected_response")
        }
        return SupplyReport(snapshot)
    }

    static func reminderReport(_ data: Data) throws -> ReminderReport {
        guard let snapshot = try? JSONDecoder().decode(ReminderSnapshot.self, from: data) else {
            throw Failure("reader", "unexpected_response")
        }
        return ReminderReport(snapshot)
    }

    static func signer(_ url: URL, identifier: String) throws -> Data {
        try Signing.signer(url, identifier: identifier)
    }

    static func run(_ command: String) throws -> Data {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw Failure("cli", "missing_executable")
        }
        let reader = executable.deletingLastPathComponent().appendingPathComponent("narwal-reader")
        let identity = try signer(executable, identifier: "local.narwal-status")
        guard try signer(reader, identifier: "local.narwal-status.reader") == identity else {
            throw Failure("signature", "reader_mismatch")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = reader
        process.arguments = [command]
        process.standardOutput = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit else { throw Failure("reader", "interrupted") }
        if process.terminationStatus != 0 { exit(1) } // reader already wrote a sanitized failure
        return result
    }

    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            switch args {
            case ["setup"], ["authorize"], ["check-access"]:
                FileHandle.standardOutput.write(try run(args[0]))
            case [], ["status"], ["status", "--app-login"]:
                let result = try report(run(args.contains("--app-login") ? "fetch-app" : "fetch"))
                FileHandle.standardOutput.write(try line(result.json))
                if !result.hasValues { exit(2) }
            case ["live"], ["live", "--app-login"]:
                let result = try liveReport(run(args.contains("--app-login") ? "live-app" : "live"))
                FileHandle.standardOutput.write(try line(result.json))
                if !result.hasValues { exit(2) }
            case ["tanks"], ["tanks", "--app-login"]:
                let result = try tankReport(run(args.contains("--app-login") ? "tanks-app" : "tanks"))
                FileHandle.standardOutput.write(try line(result.json))
                if !result.hasValues { exit(2) }
            case ["supplies"], ["supplies", "--app-login"]:
                let result = try supplyReport(run(args.contains("--app-login") ? "supplies-app" : "supplies"))
                FileHandle.standardOutput.write(try line(result.json))
                if !result.hasValues { exit(2) }
            case ["reminders"], ["reminders", "--app-login"]:
                let result = try reminderReport(run(args.contains("--app-login") ? "reminders-app" : "reminders"))
                FileHandle.standardOutput.write(try line(result.json))
            case ["--help"], ["-h"]:
                print("""
                narwal-status
                narwal-status (status | live | tanks | supplies | reminders) [--app-login]
                narwal-status check-access | authorize | setup

                  status        消耗品の状態を JSON で取得（既定）
                  live          現在の残量・充電・稼働状態を MQTT で一度だけ照会（読み取り専用 JSON）
                  tanks         ステーションの清水・汚水タンクの状態を MQTT で一度だけ照会（読み取り専用 JSON）
                  supplies      ステーションのダストバッグ健全度・洗剤の状態を MQTT で一度だけ照会（読み取り専用 JSON）
                  reminders     本体の清掃・交換リマインダーを MQTT で一度だけ照会（読み取り専用 JSON）
                  check-access  キーチェーンを読めるか確認（通信なし）
                  authorize     保存済みの項目へのアクセスを対話的に許可（通信なし）
                  setup         アカウントを非表示入力で登録・更新（通信なし）

                status、live、tanks、supplies、reminders、check-access は確認画面を出しません。
                authorization_required の場合はターミナルで authorize を実行し、
                要求元が narwal-reader、対象が narwal-status であることを確認してください。
                """)
            default:
                throw Failure("arguments", "usage_error")
            }
        } catch {
            let failure = error as? Failure ?? Failure("cli", "unexpected_error")
            if let data = try? line(failure.json) { FileHandle.standardError.write(data) }
            exit(1)
        }
    }
}
