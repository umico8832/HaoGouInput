import Darwin
import Foundation
import Carbon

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
    static func sandboxReadsSecureOwner() -> Bool {
        let alreadyEnabled = IsSecureEventInputEnabled()
        if !alreadyEnabled { precondition(EnableSecureEventInput() == noErr) }
        defer { if !alreadyEnabled { precondition(DisableSecureEventInput() == noErr) } }
        if case .owned = GuardSecureInput.current() { return true }
        return false
    }

    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let context = ProtectionFixture(directory: URL(string: base.absoluteString + "InputSourceGuard/")!, base: base)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("synthetic protected data".utf8).write(to: context.sandboxCanary!)
        let runtime = GuardRuntime(session: context)
        try runtime.restrictProcess()
        let sandboxReadsOwner = sandboxReadsSecureOwner()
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
        func cpuTime() -> Double {
            var sample = timespec()
            precondition(clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &sample) == 0)
            return Double(sample.tv_sec) + Double(sample.tv_nsec) / 1e9
        }
        let referenceStart = cpuTime()
        let resourcesStart = HaoGouGuardReadResources()
        var checksum = 0
        while cpuTime() - referenceStart < 0.1 {
            for value in 1...1000 { checksum &+= value }
        }
        let resourcesEnd = HaoGouGuardReadResources()
        let referenceElapsed = cpuTime() - referenceStart
        let measuredCPU = resourcesEnd.cpu_seconds - resourcesStart.cpu_seconds
        let session: [String: Any] = [kCGSessionUserIDKey as String: geteuid(), kCGSessionOnConsoleKey as String: true]
        let foreign = session.merging(["kCGSSessionSecureInputPID": NSNumber(value: 200)]) { _, new in new }
        let inactive = foreign.merging([kCGSessionOnConsoleKey as String: false]) { _, new in new }
        let checks = ["secure_owner_read_inside_guard_sandbox": sandboxReadsOwner,
                      "background_secure_owner_allowed": !GuardSecureInput.owner(in: [inactive, foreign]).blocks(201),
                      "foreground_secure_owner_blocked": GuardSecureInput.owner(in: [foreign]).blocks(200),
                      "missing_secure_owner_blocked": GuardSecureInput.owner(in: [inactive, session]).blocks(201),
                      "ambiguous_console_blocked": GuardSecureInput.owner(in: [foreign, foreign]).blocks(201),
                      "resource_reads_allowed_in_guard_sandbox": resourcesStart.valid == 1 && resourcesEnd.valid == 1,
                      "resource_phys_footprint_is_positive": resourcesStart.phys_footprint > 0 && resourcesEnd.phys_footprint > 0,
                      "resource_cpu_seconds_match_process_clock": checksum > 0 && measuredCPU >= 0.08 && abs(measuredCPU - referenceElapsed) < 0.02,
"own_configuration_first_creation_allowed": true,"own_configuration_read_write_allowed": loaded == .disabled,
                      "synthetic_dictionary_read_denied": denied, "ancestor_metadata_allowed": metadata,
                      "repeated_runtime_uses_existing_sandbox": true, "network_outbound_denied": networkDenied]
        precondition(checks.values.allSatisfy { $0 }, "Failed checks: \(checks.filter { !$0.value }.keys.sorted())")
        print(String(data: try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks,
            "scope": "production protection policy with synthetic protected files; no personal dictionary access"], options: .sortedKeys), encoding: .utf8)!)
    }
}
