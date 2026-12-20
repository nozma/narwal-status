import Darwin
import Foundation
import NarwalReader
import NarwalSupport

// A terminal interrupt during test-cycle should advance to cleanup, not leave
// the test running. Normal commands keep the OS default signal behavior.
private final class TrialInterrupts: @unchecked Sendable {
    private var sources = [DispatchSourceSignal]()
    private let lock = NSLock()
    private var requested = false

    init() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [weak self] in self?.request() }
            source.resume()
            sources.append(source)
        }
    }

    private func request() {
        lock.lock()
        requested = true
        lock.unlock()
    }

    var active: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }
}

package enum ControlCLI {
    package static func run() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.isEmpty || args == ["--help"] || args == ["-h"] {
                print("""
                narwal-control <start|pause|resume|stop|dock|test-cycle>
                  start       ドックから現在のマップ全体を静音で吸引清掃（1 回、完了まで継続）
                  pause       清掃を一時停止
                  resume      一時停止中の清掃を再開
                  stop        清掃を終了（帰還は別コマンド）
                  dock        ドック外で待機中の本体を帰還
                  test-cycle  短時間の吸引清掃を開始し、終了と帰還を確認
                手動専用。試運転時は本体を見守り、異常時は本体または公式アプリで停止してください。
                """)
                return
            }
            let command = try Command(args)
            let device = try await ManualDevice.open()
            let interrupts = command == .testCycle ? TrialInterrupts() : nil
            let controller = Controller(robot: device, interrupted: { interrupts?.active == true }, progress: { action in
                FileHandle.standardError.write(Data(("narwal-control " + action + "\n").utf8))
            })
            let result = await controller.run(command)
            let data = try JSONSerialization.data(withJSONObject: result.json, options: .sortedKeys)
            FileHandle.standardOutput.write(data + Data([10]))
            exit(result.exitCode)
        } catch {
            let failure = error as? Failure ?? Failure("control", "unexpected_error")
            if let data = try? JSONSerialization.data(withJSONObject: failure.json, options: .sortedKeys) {
                FileHandle.standardError.write(data + Data([10]))
            }
            exit(1)
        }
    }
}
