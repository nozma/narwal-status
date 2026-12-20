import Foundation
import NarwalReader
import NarwalSupport

@main
enum DustBinCLI {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.isEmpty || args == ["--help"] {
                print("""
                narwal-dust-bin check    ダストボックスの清掃通知と使用秒数を読み取り
                narwal-dust-bin reset    清掃後に本体のダストボックスだけをリセットして前後を比較
                reset は通知なし・使用秒数 0 でも 1 回要求します。未確認の場合は再送しないでください。
                """)
                return
            }
            let mode = try DustBin.Mode(args)
            let device = try await ManualDevice.open()
            let result = try await DustBin(device: device).run(mode)
            try write(result.json, to: .standardOutput)
            exit(result.exitCode)
        } catch {
            let failure = error as? Failure ?? Failure("dust_bin", "unexpected_error")
            try? write(failure.json, to: .standardError)
            exit(1)
        }
    }

    static func write(_ value: Object, to handle: FileHandle) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        handle.write(data + Data([10]))
    }
}
