import AppKit

#if HAOGOU_GUARD_CONTROL_FIXTURE
// 仅第二次 HT 启动使用。使用真实暂停方法，但不启动 TIS/AX 观察者，也不选择输入源。
func attachGuardControlFixture(model: GuardSettingsModel, context: GuardRuntimeContext) {
    precondition(context is GuardTestSession)
    var runtime: GuardRuntime?
    model.targetAvailable = { true }
    var granted = false
    model.permissionAvailable = { granted }
    model.requestPermission = {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { granted = true }
    }
    model.prepareRuntime = { runtime = GuardRuntime(session: context) }
    model.stopPreparedRuntime = { runtime = nil }
    model.runtimeRunning = { runtime != nil }
    model.runtimePaused = { runtime?.paused ?? false }
    model.onPause = { runtime?.togglePause() ?? false }
    let miss = GuardMiss(reason: .unrecognized("AXOutline"), applicationID: nil, date: Date())
    model.lastMiss = { runtime?.paused == true ? miss : nil }
}
#else
import Combine

private struct ControlTestFailure: Error {
    let check: String
}

@MainActor
@_cdecl("RunGuardControlTest")
public func runGuardControlTest(_ sandboxed: Bool) {
    Task { @MainActor in
        let settings = Bundle.main.bundleURL
        let session = settings.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let namespace = session.lastPathComponent
        precondition(namespace.range(of: "^HT[0-9]{3}$", options: .regularExpression) != nil)
        let prefix = "dev." + namespace.lowercased() + "t"
        precondition(Bundle.main.bundleIdentifier == prefix + ".preferences")
        let helperURL = settings.deletingLastPathComponent().appendingPathComponent("Helpers/HaoGouInputGuard.app")
        let dataRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + namespace)
        let app = dataRoot.appendingPathComponent("ControlFixture.app")
        let id = prefix + ".guardfixture"
        let synthetic = ProcessInfo.processInfo.environment["HAOGOU_CONTROL_FIXTURE"] == "1"
        let client = SettingsGuardClient()
        let observer = SettingsGuardClient()
        var replies = 0
        var observations = 0
        let reader = client.$error.dropFirst().sink { _ in replies += 1 }
        let listener = observer.$error.dropFirst().sink { _ in observations += 1 }
        var checks: [String: Bool] = [:]
        func require(_ name: String, _ ok: Bool) throws {
            checks[name] = ok
            if !ok { throw ControlTestFailure(check: name) }
        }
        func until(_ name: String, _ predicate: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            try require(name, predicate())
        }
        func helper() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: prefix + ".inputguard")
                .first { $0.bundleURL?.standardizedFileURL.path == helperURL.path && !$0.isTerminated }
        }
        var result: [String: Any] = [:]
        do {
            try require("sandboxed_settings", sandboxed)
            try require("cold_start", helper() == nil)
            client.refresh()
            try await until("initial_snapshot", { replies > 0 && client.error == nil && helper() != nil })
            try require("default_off", !client.running && !client.paused && !client.enabled && client.lastMiss == nil && client.excluded.isEmpty)
            observer.refresh()
            try await until("second_subscriber", { observations > 0 && observer.error == nil })
            if synthetic {
                client.setEnabled(true)
                try await until("enable_requires_permission", { client.error == "需要辅助功能权限" && !client.enabled })
                client.requestAccessibility()
                try await until("grant_request_and_permission_push", { client.accessibilityGranted && observer.accessibilityGranted })
                client.setEnabled(true)
                try await until("enable_prepared_runtime", { client.enabled && client.running && observer.running })
                client.pause()
                try await until("pause_and_push", { client.paused && observer.paused && client.enabled && observer.running })
                try require("miss_payload", observer.lastMiss?.appName == "未知应用" &&
                    observer.lastMiss?.reason == "不是普通输入框" && observer.lastMiss?.detail == "辅助功能角色：AXOutline" &&
                    observer.lastMiss?.date == client.lastMiss?.date)
                try require("helper_reports_permission", observer.accessibilityGranted)
                client.pause()
            } else {
                client.pause()
                try await until("pause_without_runtime_rejected", { client.error == "输入源保持尚未运行" && !client.paused })
            }
            client.add(appURL: app)
            try await until("add_and_push", {
                client.excluded.map(\.bundleID) == [id] && observer.excluded.map(\.bundleID) == [id] && client.error == nil
            })
            if synthetic { try require("pause_is_idempotent", client.paused && observer.paused) }
            try require("row_metadata", !client.excluded[0].displayName.isEmpty && client.excluded[0].icon.size.width > 0)
            client.add(appURL: dataRoot.appendingPathComponent("Missing.app"))
            try await until("invalid_add_preserves_list", { client.error != nil && client.excluded.map(\.bundleID) == [id] })
            if synthetic {
                client.resume()
                try await until("resume_and_push", { !client.paused && !observer.paused && client.error == nil })
                client.setEnabled(false)
                try await until("disable_and_push", { !client.enabled && !observer.running })
            }
            client.disconnect()
            observer.disconnect()
            try await until("idle_exit", { helper() == nil })
            let repliesBeforeRestart = replies
            client.refresh()
            try await until("saved_list_after_cold_restart", { helper() != nil && client.error == nil && client.excluded.map(\.bundleID) == [id] && replies > repliesBeforeRestart })
            client.remove(bundleID: id)
            try await until("remove_after_restart", { client.excluded.isEmpty && client.error == nil })
            client.disconnect()
            try await until("final_exit", { helper() == nil })
            result["passed"] = true
        } catch {
            result["passed"] = false
            result["failed_check"] = (error as? ControlTestFailure)?.check ?? "wait"
            result["client_error"] = client.error
        }
        withExtendedLifetime((reader, listener)) {}
        result["checks"] = checks
        result["synthetic_runtime_readiness"] = synthetic
        let report = session.appendingPathComponent("guard-control-" + (synthetic ? "pause" : "normal") + ".json")
        try JSONSerialization.data(withJSONObject: result).write(to: report, options: .atomic)
    }
}
#endif
