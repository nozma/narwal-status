import Darwin
import Foundation
import NarwalControl
import NarwalReader
import NarwalSupport

@main
enum ReplaceCLI {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.isEmpty || args == ["--help"] || args == ["-h"] {
                print("""
                narwal-replace preview <side-brush|main-brush|mop>
                narwal-replace reset   <side-brush|main-brush|mop>

                preview  対象と使用時間、交換通知、ドック待機を照会（読み取りのみ）
                reset    実際に部品を交換した後だけ使用。端末で対象を確認し、1 件だけ送信
                実験用。送信後に結果を確認できない場合は再実行せず Freo アプリを確認してください。
                """)
                return
            }
            let request = try ReplacementRequest(args)
            let lock = request.mode == .reset ? try Replacement.acquireLock() : nil
            defer { if let lock { close(lock) } }
            let device = try await ManualDevice.open()
            let result = try await Replacement(device: device).run(request, confirm: confirm)
            try write(result.json, to: .standardOutput)
            exit(result.exitCode)
        } catch {
            let failure = error as? Failure ?? Failure("replacement", "unexpected_error")
            try? write(failure.json, to: .standardError)
            exit(1)
        }
    }

    private static func confirm(_ part: ReplacementPart, used: Int) -> String? {
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1,
              tcflush(STDIN_FILENO, TCIFLUSH) == 0 else { return nil }
        let warning = part.reminderObservedOnZ10 ? "" : "この機種で交換コードと部品の対応は未確認です。\n"
        let prompt = """
        \(warning)\(part.cloudName) の使用時間は \(used) 秒です。交換コード \(part.replacementCode) だけを送信します。
        元に戻せません。実際に交換済みの場合だけ「\(part.confirmation)」と入力してください。
        それ以外の入力で中止します。>\u{20}
        """
        FileHandle.standardError.write(Data(prompt.utf8))
        return readLine()
    }

    private static func write(_ value: Object, to handle: FileHandle) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        handle.write(data + Data([10]))
    }
}
