import Foundation
import NarwalControl
import NarwalReader
import NarwalSupport

@main
enum RemoteCLI {
    static func verify() throws {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw Failure("signature", "signed_install_required")
        }
        let reader = executable.deletingLastPathComponent().appendingPathComponent("narwal-reader")
        let identity = try Signing.signer(executable, identifier: "local.narwal-status.remote")
        guard try Signing.signer(reader, identifier: "local.narwal-status.reader") == identity else {
            throw Failure("signature", "reader_mismatch")
        }
    }

    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.isEmpty || args == ["--help"] {
                print("""
                narwal-remote preview
                narwal-remote <start|stop|dock> <UUIDv4>
                narwal-remote replace-preview <side-brush|main-brush|mop>
                narwal-remote replace-reset <side-brush|main-brush|mop> <preview_id>
                narwal-remote check-access | authorize  (Mac の所有者用)
                """)
                return
            }
            try verify()
            if args == ["authorize"] || args == ["check-access"] {
                try ManualDevice.checkRemoteAccess(interactive: args == ["authorize"])
                print(#"{"authorized":true}"#)
                return
            }
            let result: RemoteResult
            if args.first == "replace-preview" || args.first == "replace-reset" {
                result = try await RemoteReplacement(args).perform()
            } else {
                result = try await RemoteRequest(args).perform()
            }
            let json = try JSONSerialization.data(withJSONObject: result.json, options: .sortedKeys)
            FileHandle.standardOutput.write(json + Data([10]))
            exit(result.code)
        } catch {
            let failure = error as? Failure ?? Failure("remote", "unexpected_error")
            if let data = try? JSONSerialization.data(withJSONObject: failure.json, options: .sortedKeys) {
                FileHandle.standardError.write(data + Data([10]))
            }
            exit(1)
        }
    }
}
