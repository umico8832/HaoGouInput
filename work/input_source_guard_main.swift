import AppKit
import ApplicationServices
import Carbon
import Darwin
import Foundation

@main
enum InputSourceGuardDevelopmentMain {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 3, ["--preflight", "--run-test", "--sandbox-check", "--lifecycle-test"].contains(args[1]) else { throw GuardError.invalidSession }
            let session = try GuardTestSession(path: args[2], allowBackground: ["--sandbox-check","--lifecycle-test"].contains(args[1]))
            let environment = GuardMacEnvironment(targetID: session.source)
            if args[1] == "--preflight" {
                let result: [String: Any] = ["test_source_available": environment.targetAvailable(),
                    "accessibility_authorized": AXIsProcessTrusted(), "development_only": true,
                    "input_source_selected": false, "window_opened": false]
                print(String(data: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), encoding: .utf8)!)
                return
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let runtime = GuardRuntime(session: session)
            defer { runtime.finish() }
            if args[1] == "--sandbox-check" {
                let passed = try runtime.checkSandbox()
                print("{\"passed\":\(passed),\"synthetic_fixture_denied\":\(passed)}")
                if !passed { exit(1) }
                return
            }
            try runtime.start(lifecycleOnly: args[1] == "--lifecycle-test")
            FileHandle.standardOutput.write(Data("{\"started\":true,\"lifecycle_only\":\(args[1] == "--lifecycle-test")}\n".utf8))
            CFRunLoopRun()
            withExtendedLifetime(runtime) {}
        } catch {
            FileHandle.standardError.write(Data("Input guard refused this development session; no restoration started.\n".utf8))
            exit(78)
        }
    }
}
