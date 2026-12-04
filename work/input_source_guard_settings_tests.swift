import AppKit
import Darwin
import Foundation

private struct SettingsFixtureContext: GuardRuntimeContext {
    let source = "dev.ht999t.inputmethod.test.pinyin"
    let directory: URL
    let validated: Bool
    let owner: pid_t? = nil
    let additionalProtectedPaths: [String] = []
    let sandboxCanary: URL? = nil
    func configuration() throws -> InputSourceGuardConfiguration { try GuardFileStore.load(directory) }
}

@main
enum GuardSettingsTests {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let app = root.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "dev.ht999t.guardfixture", "CFBundleName": "Fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        var checks: [String: Bool] = [:]
        func check(_ name: String, _ result: Bool) { precondition(result, name); checks[name] = result }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let base = root.path.hasPrefix(home.path + "/") ? home : URL(fileURLWithPath: "/", isDirectory: true)
        let relative = String(root.path.dropFirst(base.path == "/" ? 1 : base.path.count + 1))
        let firstDirectory = base.appendingPathComponent(relative + "/Application Support/Fixture/InputMethod/FixturePY/InputSourceGuard", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        check("missing_directory_path_is_canonical", GuardFileStore.isCanonical(firstDirectory))
        func makeController(context: GuardRuntimeContext, targetAvailable: @escaping () -> Bool) -> GuardSettingsController {
            let model = GuardSettingsModel(context: context, targetAvailable: targetAvailable)
            let controller = GuardSettingsController(model: model)
            model.changed = { [weak controller] in controller?.refresh() }
            return controller
        }
        let first = makeController(context: SettingsFixtureContext(directory: firstDirectory, validated: false), targetAvailable: { true })
        try first.model.addApplication(app)
        check("first_application_creates_nested_configuration", (try GuardFileStore.load(firstDirectory)).excluded == ["dev.ht999t.guardfixture"])
        let reopened = makeController(context: SettingsFixtureContext(directory: firstDirectory, validated: false), targetAvailable: { true })
        check("first_application_survives_reopen", reopened.model.configuration.excluded == first.model.configuration.excluded && reopened.table.numberOfRows == 1)
        let invalid = root.appendingPathComponent("invalid.app", isDirectory: true)
        do { try first.model.addApplications([app, invalid]); check("invalid_selection_rejected", false) }
        catch { check("invalid_selection_rejected", true) }
        check("invalid_batch_preserves_configuration", first.model.configuration == reopened.model.configuration)
        first.refresh()
        check("application_error_survives_refresh", first.status.stringValue == "无法识别所选应用，请选择应用程序包")
        chmod(firstDirectory.path, 0o500)
        do { try first.model.addApplication(app); check("application_save_failure_rejected", false) }
        catch { check("application_save_failure_rejected", true) }
        first.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        check("save_error_survives_focus_return", first.status.stringValue == "应用列表未保存，请重试")
        chmod(firstDirectory.path, 0o700)
        try first.model.addApplication(app)
        check("retry_clears_error_without_duplicates", first.status.stringValue == "此版本暂未开放自动保持" && first.model.configuration.excluded.count == 1)
        let blocked = makeController(context: SettingsFixtureContext(directory: root.appendingPathComponent("blocked", isDirectory: true), validated: false), targetAvailable: { true })
        blocked.model.permissionAvailable = { true }; blocked.refresh()
        check("unverified_build_cannot_enable", !blocked.checkbox.isEnabled)
        do { try blocked.model.setEnabled(true); check("unverified_enable_rejected", false) }
        catch { check("unverified_enable_rejected", true) }
        let context = SettingsFixtureContext(directory: root.appendingPathComponent("configuration", isDirectory: true), validated: true)
        let controller = makeController(context: context, targetAvailable: { true })
        controller.model.permissionAvailable = { true }
        check("default_off", controller.model.configuration == .disabled)
        try controller.model.addApplication(app)
        try controller.model.addApplication(app)
        check("application_ids_saved_without_duplicates", controller.model.configuration.excluded == ["dev.ht999t.guardfixture"])
        check("adding_application_does_not_enable", !controller.model.configuration.enabled)
        var prepared = false
        var paused = false
        controller.model.prepareRuntime = { prepared = true }
        controller.model.stopPreparedRuntime = { prepared = false }
        controller.model.runtimeRunning = { prepared }
        controller.model.runtimePaused = { paused }
        controller.model.onPause = { paused.toggle();return paused }
        try controller.model.setEnabled(true)
        let enabledValue = try GuardFileStore.load(context.directory)
        check("enable_commits_only_after_preparation", prepared && enabledValue.enabled)
        controller.pauseButton.performClick(nil);controller.refresh()
        check("pause_survives_window_refresh", paused && controller.status.stringValue == "已临时暂停" && controller.pauseButton.title == "继续保持")
        try controller.model.addApplication(app)
        check("pause_display_survives_list_save", paused && controller.status.stringValue == "已临时暂停")
        controller.pauseButton.performClick(nil)
        check("resume_refreshes_status", !paused && controller.status.stringValue == "已开启" && controller.pauseButton.title == "临时暂停")
        try controller.model.setEnabled(false)
        let disabledValue = try GuardFileStore.load(context.directory)
        check("disable_stops_and_persists", !prepared && !disabledValue.enabled)
        controller.model.prepareRuntime = { throw GuardError.invalidSession }
        do { try controller.model.setEnabled(true); check("failed_prepare_rejected", false) }
        catch { check("failed_prepare_rejected", true) }
        check("failed_prepare_keeps_disk_disabled", !(try GuardFileStore.load(context.directory)).enabled)
        controller.model.prepareRuntime = { prepared = true }
        try controller.model.setEnabled(true)
        controller.model.permissionAvailable = { false }; controller.refresh()
        check("revoked_permission_still_allows_disable", controller.checkbox.isEnabled)
        try controller.model.setEnabled(false)
        controller.model.permissionAvailable = { true }; controller.refresh()
        let before = try Data(contentsOf: context.directory.appendingPathComponent("configuration.json"))
        chmod(context.directory.path, 0o500)
        do { try controller.model.setEnabled(true); check("save_failure_rejected", false) }
        catch { check("save_failure_rejected", true) }
        chmod(context.directory.path, 0o700)
        let afterFailure = try Data(contentsOf: context.directory.appendingPathComponent("configuration.json"))
        check("save_failure_preserves_disabled_configuration", !controller.model.configuration.enabled && before == afterFailure)
        try controller.model.setEnabled(true)
        controller.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        controller.removeButton.performClick(nil)
        check("removing_last_exclusion_keeps_enabled", controller.model.configuration.excluded.isEmpty && controller.model.configuration.enabled && prepared)
        check("empty_exclusion_message_visible", !controller.emptyLabel.isHidden && controller.emptyLabel.stringValue == "所有应用都会自动换回")
        try controller.model.setEnabled(false)
        try controller.model.setEnabled(true)
        check("empty_exclusions_can_enable", controller.model.configuration.enabled && controller.checkbox.isEnabled)
        check("guard_copy_matches_contract", controller.checkbox.title == "自动换回好狗输入法" && controller.table.tableColumns.first?.title == "不自动换回的应用")
        for size in [NSSize(width: 480, height: 350), NSSize(width: 540, height: 380), NSSize(width: 680, height: 460)] {
            controller.window!.setContentSize(size)
            controller.window!.contentView!.layoutSubtreeIfNeeded()
            let bounds = controller.window!.contentView!.bounds
            check("controls_fit_\(Int(size.width))", controller.window!.contentView!.subviews.allSatisfy { bounds.insetBy(dx: -1, dy: -1).contains($0.frame) })
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            controller.window!.appearance = NSAppearance(named: appearance)
            check("appearance_\(appearance.rawValue)", controller.window!.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
        }
        let unrelated = root.appendingPathComponent("unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let redirected = root.appendingPathComponent("redirected", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: redirected, withDestinationURL: unrelated)
        do { try GuardFileStore.save(.disabled, directory: redirected); check("redirected_storage_rejected", false) }
        catch { check("redirected_storage_rejected", true) }
        check("unrelated_directory_unchanged", (try FileManager.default.contentsOfDirectory(atPath: unrelated.path)).isEmpty)
        check("test_windows_never_shown", NSApp.windows.allSatisfy { !$0.isVisible })
        print(String(data: try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks,
            "scope": "AppKit controls and configuration storage with synthetic app metadata; no runtime source selection"], options: .sortedKeys), encoding: .utf8)!)
    }
}
