import AppKit
import ApplicationServices
import Carbon
import Darwin
import Foundation

private struct FrontendContext: GuardRuntimeContext {
    let source: String
    let directory: URL
    let excludedID: String
    let owner: pid_t? = nil
    let validated = true
    let additionalProtectedPaths: [String] = []
    let sandboxCanary: URL? = nil

    func configuration() throws -> InputSourceGuardConfiguration {
        let value = try GuardFileStore.load(directory)
        guard value.source == source, value.excluded == [excludedID] else { throw GuardError.invalidSession }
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
                  info["HaoGouFrontendRole"] as? String == "helper",
                  Bundle.main.bundleIdentifier == "dev.haogou.ht.guardfrontend" else { throw GuardError.invalidSession }
            let request = try JSONSerialization.jsonObject(with: GuardFileStore.read(directory.appendingPathComponent("request.json"), limit: 32768)) as? [String: Any]
            guard let request, let runID = request["run_id"] as? String, UUID(uuidString: runID) != nil,
                  let owner = request["owner_pid"] as? Int32, owner > 1, kill(owner, 0) == 0,
                  let mode = request["mode"] as? String, ["preflight", "runtime"].contains(mode),
                  let source = info["HaoGouGuardTargetSource"] as? String,
                  source == prefix + ".inputmethod.test.pinyin", request["test_source"] as? String == source
            else { throw GuardError.invalidSession }
            nonisolated func write(_ name: String, _ value: [String: Any]) throws {
                var report = value
                report["run_id"] = runID
                report["helper_pid"] = getpid()
                report["helper_bundle"] = Bundle.main.bundlePath
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent(name), options: .atomic)
            }
            nonisolated func writeTrace() throws {
                var trace = GuardFrontendTrace.shared.snapshot()
                trace["mode"] = mode
                try write("trace.json", trace)
            }
            let trusted = AXIsProcessTrusted()
            GuardFrontendTrace.shared.record("helper_start", ["mode": mode, "accessibility_trusted": trusted])
            if mode == "preflight" {
                try writeTrace()
                try write("preflight.json", ["accessibility_trusted": trusted,
                                             "window_opened": false, "input_source_selection_attempted": false,
                                             "key_events_posted": false])
                return
            }
            guard trusted else {
                try writeTrace()
                try write("runtime.json", ["runtime_started": false, "accessibility_trusted": false, "status": "pending_accessibility"])
                return
            }
            let runtimeDirectory = directory.appendingPathComponent("runtime")
            try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            let config = InputSourceGuardConfiguration(schema: 2, enabled: true, excluded: [prefix + ".guardoutside"], source: source)
            try JSONEncoder().encode(config).write(to: runtimeDirectory.appendingPathComponent("configuration.json"), options: .atomic)
            let context = FrontendContext(source: source, directory: runtimeDirectory, excludedID: prefix + ".guardoutside")
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let runtime = GuardRuntime(session: context)
            runtime.environment.frontendApplications = [prefix + ".guardfixture", prefix + ".guardoutside"]
            runtime.onFinish = {
                runtime.environment.flushTrace {
                    GuardFrontendTrace.shared.record("helper_finish")
                    do { try writeTrace() }
                    catch { exit(74) }
                    app.terminate(nil)
                }
            }
            let baseline = runtime.environment.activitySnapshot()
            let resources = HaoGouGuardReadResources()
            let started = ProcessInfo.processInfo.systemUptime
            do { try runtime.start() }
            catch {
                GuardFrontendTrace.shared.record("runtime_start_failed")
                try writeTrace()
                try write("runtime.json", ["runtime_started": false, "accessibility_trusted": trusted, "status": "pending_runtime_preconditions"])
                return
            }
            try write("runtime.json", ["runtime_started": true, "accessibility_trusted": trusted])
            var idleFinished = false
            var sourceStayedTarget = runtime.environment.currentSource() == .target
            let sourceObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { _ in
                if !idleFinished && runtime.environment.currentSource() != .target { sourceStayedTarget = false }
            }
            let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                if !idleFinished {
                    sourceStayedTarget = sourceStayedTarget && runtime.environment.currentSource() == .target
                    if elapsed >= 60 {
                        let activity = runtime.environment.activitySnapshot()
                        let end = HaoGouGuardReadResources()
                        let queries = activity.focusQueries - baseline.focusQueries
                        let subscriptions = activity.applicationSubscriptions - baseline.applicationSubscriptions
                        let measured = resources.valid == 1 && end.valid == 1
                        let passed = sourceStayedTarget && queries == 0 && subscriptions == 0 && measured
                        do {
                            try write("idle.json", ["passed": passed, "duration_seconds": elapsed,
                                "source_stayed_target": sourceStayedTarget, "focus_queries": queries,
                                "application_subscriptions": subscriptions, "resources_measured": measured,
                                "cpu_seconds": end.cpu_seconds - resources.cpu_seconds,
                                "phys_footprint_start": resources.phys_footprint,
                                "phys_footprint_end": end.phys_footprint])
                        } catch { runtime.finish() }
                        idleFinished = true
                    }
                }
                let stop = try? JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("stop.json"))) as? [String: Any]
                if stop?["run_id"] as? String == runID || kill(owner, 0) != 0 || elapsed > 125 {
                    runtime.finish()
                }
            }
            app.run()
            timer.invalidate()
            DistributedNotificationCenter.default().removeObserver(sourceObserver)
            runtime.finish()
        } catch { exit(78) }
    }
}
