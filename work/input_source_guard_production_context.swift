import AppKit
import Darwin
import Foundation

struct GuardProductionContext: GuardRuntimeContext {
    let source: String
    let directory: URL
    let validated: Bool
    let owner: pid_t? = nil
    let additionalProtectedPaths: [String] = []
    let sandboxCanary: URL? = nil

    init(bundle: Bundle = .main) throws {
        let helper = bundle.bundleURL.standardizedFileURL
        let host = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard helper.resolvingSymlinksInPath() == helper,
              helper.lastPathComponent == "HaoGouInputGuard.app",
              helper.deletingLastPathComponent().lastPathComponent == "Helpers",
              let info = Bundle(url: host)?.infoDictionary,
              let identifier = info["CFBundleIdentifier"] as? String else { throw GuardError.invalidSession }
        let expected: [String: String] = ["dev.haogou.inputmethod": "dev.haogou.inputmethod.pinyin",
                                        "dev.sgoff.inputmethod.sogou": "dev.sgoff.inputmethod.sogou.pinyin"]
        guard let source = expected[identifier], bundle.infoDictionary?["HaoGouGuardTargetSource"] as? String == source
        else { throw GuardError.invalidSession }
        let helperID="dev.haogou.inputguard"+(identifier=="dev.sgoff.inputmethod.sogou" ? ".legacy" : "")
        guard bundle.bundleIdentifier==helperID else { throw GuardError.invalidSession }
        self.source = source
        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(operatingSystem.majorVersion).\(operatingSystem.minorVersion).\(operatingSystem.patchVersion)"
        validated = info["HaoGouGuardValidated"] as? Bool == true && bundle.infoDictionary?["HaoGouGuardValidated"] as? Bool == true &&
            bundle.infoDictionary?["HaoGouGuardValidationOS"] as? String == version
        directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/HaoGouInput/InputMethod/HaoGouPY/InputSourceGuard", isDirectory: true)
    }

    func configuration() throws -> InputSourceGuardConfiguration {
        let value = try GuardFileStore.load(directory)
        if value.enabled && value.source != source { throw GuardError.invalidConfiguration }
        return value
    }
}
