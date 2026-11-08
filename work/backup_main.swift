import AppKit

@main enum HaoGouBackupMain {
    static func main() {
        do {
            let context = try BackupContext()
            try context.restrictProcess()
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = BackupApplication(context)
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        } catch {
#if !HAOGOU_BACKUP_TESTING
            let app = NSApplication.shared; app.setActivationPolicy(.accessory)
            let alert = NSAlert(); alert.messageText = "无法打开备份与恢复"
            alert.informativeText = (error as? BackupError)?.localizedDescription ?? BackupError.io.localizedDescription
            alert.runModal()
#endif
            exit(78)
        }
    }
}
