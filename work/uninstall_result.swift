enum SettingsUninstallResult: Codable {
    case success
    case cancelled
    case failure(String)
}
