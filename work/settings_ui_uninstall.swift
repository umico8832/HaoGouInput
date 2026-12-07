import AppKit
import Foundation

@MainActor
enum SettingsUninstaller {
    private static var inProgress = false

    static func uninstall(trashData: Bool = false) async -> SettingsUninstallResult {
        guard !inProgress else { return .failure("正在卸载好狗输入法。") }
        guard Bundle.main.bundleIdentifier == "dev.sgoff.SGOffPreference",
              Bundle.main.bundleURL.path == "/Library/Input Methods/SGOffInput.app/Contents/SGOffPreference.app" else {
            return .failure("请从已安装的好狗输入法打开设置。")
        }
        inProgress = true
        defer { inProgress = false }

        do {
            let result = try await launchHelper(trashData: trashData)
            if case .success = result {
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return result
        } catch {
            return .failure("无法完成卸载。\(error.localizedDescription)")
        }
    }

    private static func launchHelper(trashData: Bool) async throws -> SettingsUninstallResult {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("haogou-uninstall-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let reply = directory.appendingPathComponent("result.json")
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/HaoGouUninstall.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        configuration.promptsUserIfNeeded = false
        configuration.arguments = ["settings-uninstall", reply.path, "--settings-pid", String(getpid())]
            + (trashData ? ["--trash-data"] : [])
        let application = try await NSWorkspace.shared.openApplication(at: helper, configuration: configuration)
        while !application.isTerminated {
            // 卸载是独立进程，关掉界面任务不能中断已经授权的操作。
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { continuation.resume() }
            }
        }
        guard fm.fileExists(atPath: reply.path) else { return .failure("卸载工具未返回结果。") }
        return try JSONDecoder().decode(SettingsUninstallResult.self, from: Data(contentsOf: reply))
    }
}
