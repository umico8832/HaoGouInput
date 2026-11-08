import Darwin
import Foundation

private struct ProtectionFixture: GuardRuntimeContext {
    let directory: URL
    let base: URL
    let source = "dev.ht999t.inputmethod.test.pinyin"
    let owner: pid_t? = nil
    let validated = true
    var additionalProtectedPaths: [String] { [base.path] }
    var sandboxCanary: URL? { base.appendingPathComponent("synthetic-dictionary") }
    func configuration() throws -> InputSourceGuardConfiguration { try GuardFileStore.load(directory) }
}

@main
enum GuardSandboxTests {
    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let context = ProtectionFixture(directory: URL(string: base.absoluteString + "InputSourceGuard/")!, base: base)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("synthetic protected data".utf8).write(to: context.sandboxCanary!)
        let runtime = GuardRuntime(session: context)
        try runtime.restrictProcess()
        try GuardFileStore.save(.disabled, directory: context.directory)
        let loaded = try GuardFileStore.load(context.directory)
        try GuardFileStore.save(loaded, directory: context.directory)
        let descriptor = open(context.sandboxCanary!.path, O_RDONLY | O_NOFOLLOW)
        let denied = descriptor < 0 && (errno == EACCES || errno == EPERM)
        if descriptor >= 0 { close(descriptor) }
        let metadata = (try? FileManager.default.attributesOfItem(atPath: base.path)) != nil
        try GuardRuntime(session: context).restrictProcess()
        let socketFD = socket(AF_INET, SOCK_DGRAM, 0)
        var networkDenied = false
        if socketFD < 0 { networkDenied = errno == EPERM || errno == EACCES }
        else {
            var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET); address.sin_port = UInt16(9).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var byte: UInt8 = 0
            let sent = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socketFD, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            networkDenied = sent < 0 && (errno == EPERM || errno == EACCES)
            close(socketFD)
        }
        let checks = ["own_configuration_first_creation_allowed": true,"own_configuration_read_write_allowed": loaded == .disabled,
                      "synthetic_dictionary_read_denied": denied, "ancestor_metadata_allowed": metadata,
                      "repeated_runtime_uses_existing_sandbox": true, "network_outbound_denied": networkDenied]
        precondition(checks.values.allSatisfy { $0 })
        print(String(data: try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks,
            "scope": "production protection policy with synthetic protected files; no personal dictionary access"], options: .sortedKeys), encoding: .utf8)!)
    }
}
