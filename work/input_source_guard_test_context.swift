import AppKit
import ApplicationServices
import Carbon
import Darwin
import Foundation

struct GuardTestSession: GuardRuntimeContext {
    let root: URL
    let namespace: String
    let source: String
    let owner: pid_t?
    let directory: URL
    var validated: Bool { true }
    var additionalProtectedPaths: [String] { [root.appendingPathComponent("protected-fixture").path] }
    var sandboxCanary: URL? { root.appendingPathComponent("protected-fixture/permission-canary") }
    var fixtureID: String { "dev." + namespace.lowercased() + "t.guardfixture" }

    init(path: String, allowBackground: Bool = false, workspaceLaunch: Bool = false) throws {
        root = URL(fileURLWithPath: path).standardizedFileURL
        namespace = root.lastPathComponent
        guard namespace.range(of: "^HT[0-9]{3}$", options: .regularExpression) != nil,
              root.resolvingSymlinksInPath() == root,
              root.deletingLastPathComponent().lastPathComponent == "private",
              let work = Bundle.main.infoDictionary?["HaoGouDevelopmentWorkDirectory"] as? String,
              root.deletingLastPathComponent().deletingLastPathComponent().path == work
        else { throw GuardError.invalidSession }
        let dataRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/" + namespace, isDirectory: true)
        let descriptor = workspaceLaunch ? dataRoot.appendingPathComponent("test-session.json") : root.appendingPathComponent("session.json")
        let data = try Self.readRegularFile(descriptor, limit: 1_048_576)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["ready"] as? Bool == true, let foreground=value["foreground"] as? Bool, allowBackground || foreground,
              value["archived"] as? Bool != true,
              value["namespace"] as? String == namespace,
              value["app"] as? String == root.appendingPathComponent("HaoGouInput.app").path,
              let pid = value["owner_pid"] as? Int32, pid > 1
        else { throw GuardError.invalidSession }
        directory = (workspaceLaunch && !foreground ? dataRoot : root).appendingPathComponent("input-source-guard", isDirectory: true)
        let suffix = value["identity_schema"] as? Int == 2 ? ".inputmethod.test.pinyin" : ".inputmethod.pinyin"
        source = "dev." + namespace.lowercased() + "t" + suffix
        guard value["source_id"] as? String == source else { throw GuardError.invalidSession }
        owner = pid
    }

    static func readRegularFile(_ url: URL, limit: Int) throws -> Data {
        try GuardFileStore.read(url, limit: limit)
    }

    func configuration() throws -> InputSourceGuardConfiguration {
        let value = try InputSourceGuardConfiguration.decode(
            Self.readRegularFile(directory.appendingPathComponent("configuration.json"), limit: 32_768))
        guard Set(value.excluded).isSubset(of: [fixtureID]), value.source == nil || value.source == source else { throw GuardError.invalidConfiguration }
        return value
    }
}
