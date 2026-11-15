import AppKit
import ApplicationServices
import Carbon
import Darwin
import Foundation

private struct FrontendContext: GuardRuntimeContext {
    let source: String
    let directory: URL
    let fixtureID: String
    let owner: pid_t? = nil
    let validated = true
    let additionalProtectedPaths: [String] = []
    let sandboxCanary: URL? = nil

    func configuration() throws -> InputSourceGuardConfiguration {
        let value = try GuardFileStore.load(directory)
        guard value.source == source, value.applications == [fixtureID] else { throw GuardError.invalidSession }
        return value
    }
}

@main
private enum GuardFrontendMain {
    static func main() {
        do {
            guard let info = Bundle.main.infoDictionary,
                  let namespace = info["HaoGouFrontendNamespace"] as? String,
                  namespace.range(of: "^HT[0-9]{3}$", options: .regularExpression) != nil,
                  let path = info["HaoGouFrontendDirectory"] as? String else { throw GuardError.invalidSession }
            let prefix = "dev." + namespace.lowercased() + "t"
            let directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/" + namespace + "/guard-frontend")
            guard path == directory.path, directory.resolvingSymlinksInPath() == directory,
                  Bundle.main.bundleIdentifier == prefix + ".guardfrontend" else { throw GuardError.invalidSession }
            let request = try JSONSerialization.jsonObject(with: GuardFileStore.read(directory.appendingPathComponent("request.json"), limit: 32768)) as? [String: Any]
            guard let request, let runID = request["run_id"] as? String, UUID(uuidString: runID) != nil,
                  let owner = request["owner_pid"] as? Int32, owner > 1, kill(owner, 0) == 0,
                  let mode = request["mode"] as? String, ["preflight", "runtime"].contains(mode),
                  let source = info["HaoGouGuardTargetSource"] as? String,
                  source == prefix + ".inputmethod.test.pinyin", request["test_source"] as? String == source
            else { throw GuardError.invalidSession }
            func write(_ name: String, _ value: [String: Any]) throws {
                var report = value
                report["run_id"] = runID
                report["helper_pid"] = getpid()
                report["helper_bundle"] = Bundle.main.bundlePath
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent(name), options: .atomic)
            }
            let trusted = AXIsProcessTrusted()
            if mode == "preflight" {
                var focused: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &focused)
                try write("preflight.json", ["accessibility_trusted": trusted, "ax_status": status.rawValue,
                                             "window_opened": false, "input_source_selection_attempted": false,
                                             "key_events_posted": false])
                return
            }
            guard trusted else {
                try write("runtime.json", ["runtime_started": false, "accessibility_trusted": false, "status": "pending_accessibility"])
                return
            }
            let runtimeDirectory = directory.appendingPathComponent("runtime")
            try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            let config = InputSourceGuardConfiguration(schema: 1, enabled: true, applications: [prefix + ".guardfixture"], source: source)
            try JSONEncoder().encode(config).write(to: runtimeDirectory.appendingPathComponent("configuration.json"), options: .atomic)
            let context = FrontendContext(source: source, directory: runtimeDirectory, fixtureID: prefix + ".guardfixture")
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let runtime = GuardRuntime(session: context)
            runtime.onFinish = { app.terminate(nil) }
            do { try runtime.start() }
            catch {
                try write("runtime.json", ["runtime_started": false, "accessibility_trusted": trusted, "status": "pending_runtime_preconditions"])
                return
            }
            try write("runtime.json", ["runtime_started": true, "accessibility_trusted": trusted])
            let started = ProcessInfo.processInfo.systemUptime
            let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                let stop = try? JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("stop.json"))) as? [String: Any]
                if stop?["run_id"] as? String == runID || kill(owner, 0) != 0 || ProcessInfo.processInfo.systemUptime - started > 45 {
                    runtime.finish()
                }
            }
            app.run()
            timer.invalidate()
            runtime.finish()
        } catch { exit(78) }
    }
}
