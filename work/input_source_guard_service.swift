import AppKit
import Carbon
import Darwin
import Foundation

protocol GuardRuntimeContext {
    var source: String { get }
    var directory: URL { get }
    var owner: pid_t? { get }
    var validated: Bool { get }
    var additionalProtectedPaths: [String] { get }
    var sandboxCanary: URL? { get }
    func configuration() throws -> InputSourceGuardConfiguration
}

final class GuardRuntime {
    private static var protectedDirectory: URL?
    let session: GuardRuntimeContext
    let environment: GuardMacEnvironment
    let coordinator: GuardCoordinator
    private var notifications: [(NotificationCenter, NSObjectProtocol)] = []
    private var sources: [(Int32, DispatchSourceSignal)] = []
    private var ownerWatch: DispatchSourceProcess?
    private var directoryWatch: DispatchSourceFileSystemObject?
    private var lockDescriptor: Int32 = -1
    private(set) var paused = false
    private var finished = false
    var onStateChange: (() -> Void)?
    var onFinish: (() -> Void)?
    var onTerminateRequest: (() -> Void)?

    init(session: GuardRuntimeContext) {
        self.session = session
        environment = GuardMacEnvironment(targetID: session.source)
        coordinator = GuardCoordinator(environment: environment)
    }

    func start(lifecycleOnly: Bool = false, prepared: Bool = false) throws {
        guard session.validated, GuardFileStore.isCanonical(session.directory) else { throw GuardError.invalidSession }
        if let owner = session.owner { guard owner == getppid(), kill(owner, 0) == 0 else { throw GuardError.invalidSession } }
        let configuration = try session.configuration()
        if lifecycleOnly {
            guard !configuration.enabled else { throw GuardError.invalidConfiguration }
        } else {
            guard configuration.enabled || prepared else { throw GuardError.invalidConfiguration }
            guard environment.targetAvailable(), AXIsProcessTrusted() else { throw GuardError.invalidSession }
        }
        lockDescriptor = open(session.directory.appendingPathComponent("lock").path,
                              O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        var info = stat()
        guard lockDescriptor >= 0, fstat(lockDescriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw GuardError.invalidProfile }
        try installSandbox()
        environment.changed = { [weak self] in self?.coordinator.refresh() }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observe(workspace, name) { [weak self] in self?.coordinator.refresh() }
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observe(workspace, name) { [weak self] in self?.coordinator.suspend(true) }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didWakeNotification] {
            observe(workspace, name) { [weak self] in self?.coordinator.suspend(false) }
        }
        observe(DistributedNotificationCenter.default(),
                Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)) { [weak self] in
            self?.coordinator.refresh(sourceNotification: true)
        }
        for number in [SIGTERM, SIGINT, SIGUSR1] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if number == SIGUSR1 { _ = self.togglePause() }
                else { self.finish(); self.onTerminateRequest?() }
            }
            source.resume(); sources.append((number,source))
        }
        if let ownerPID = session.owner {
            let owner = DispatchSource.makeProcessSource(identifier: ownerPID, eventMask: .exit, queue: .main)
            owner.setEventHandler { [weak self] in self?.finish() }
            owner.resume(); ownerWatch = owner
        }
        let directoryFD = open(session.directory.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw GuardError.invalidProfile }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: directoryFD,
                                                               eventMask: [.write, .delete, .rename], queue: .main)
        watch.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                let configuration = try self.session.configuration()
                if lifecycleOnly || !configuration.enabled { self.finish(); return }
                if configuration != self.coordinator.policy.configuration {
                    try self.coordinator.configure(configuration)
                    self.coordinator.pause(self.paused)
                    self.onStateChange?()
                }
            } catch { self.finish() }
        }
        watch.setCancelHandler { close(directoryFD) }
        watch.resume(); directoryWatch = watch
        try coordinator.configure(configuration)
    }

    func togglePause() -> Bool {
        paused.toggle()
        coordinator.pause(paused)
        onStateChange?()
        return paused
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, action: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
        notifications.append((center, token))
    }

    func restrictProcess() throws { try installSandbox() }

    private func installSandbox() throws {
        if let protectedDirectory = Self.protectedDirectory {
            guard protectedDirectory == session.directory else { throw GuardError.invalidProfile }
            return
        }
        func literal(_ path: String) throws -> String {
            String(data: try JSONEncoder().encode(path), encoding: .utf8)!
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let programs = ["/Library/Input Methods/SogouInput.app", "/Library/Input Methods/SGOffInput.app",
                        home + "/Library/Input Methods/HaoGouInput.app"]
        let paths = session.additionalProtectedPaths + (session.owner == nil ? [] : programs) +
            ["Sogou", "SGOff", "HaoGouInput", "com.sogou.inputmethod.sogou"].map { home + "/Library/Application Support/" + $0 }
        let roots = Set(paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        let directory = session.directory.path
        let deny = try roots.map { root -> String in
            let path = "(subpath " + (try literal(root)) + ")"
            if directory.hasPrefix(root + "/") {
                return "(require-all " + path + " (require-not (subpath " + (try literal(directory)) + ")))"
            }
            return path
        }.joined(separator: " ")
        let readOperation = session.owner == nil ? "file-read-data" : "file-read*"
        let programWriteDeny = try programs.map { "(subpath " + (try literal($0)) + ")" }.joined(separator: " ")
        let profile = "(version 1)(allow default)(deny network*)(deny process-exec)" +
            "(deny " + readOperation + " file-write* " + deny + ")" +
            "(deny file-write* " + programWriteDeny + ")" +
            "(deny file-write* (subpath " + (try literal(Bundle.main.bundlePath)) + ")" +
            " (subpath " + (try literal(home + "/Library/LaunchAgents")) + ") (subpath \"/Library/LaunchAgents\"))"
        let result = profile.withCString { HaoGouGuardApplySandbox($0) }
        guard result == 0 else { throw GuardError.invalidProfile }
        Self.protectedDirectory = session.directory
    }

    func checkSandbox() throws -> Bool {
        guard let canary = session.sandboxCanary else { throw GuardError.invalidSession }
        _ = try GuardFileStore.read(canary, limit: 1024)
        try installSandbox()
        let descriptor = open(canary.path, O_RDONLY | O_NOFOLLOW)
        if descriptor >= 0 { close(descriptor); return false }
        return errno == EACCES || errno == EPERM
    }

    func finish() {
        guard !finished else { return }
        finished = true
        coordinator.stop(); environment.stop()
        for (center, token) in notifications { center.removeObserver(token) }
        notifications.removeAll()
        directoryWatch?.cancel(); directoryWatch = nil
        ownerWatch?.cancel(); ownerWatch = nil
        for (number,source) in sources { source.cancel();signal(number,SIG_DFL) }; sources.removeAll()
        if lockDescriptor >= 0 { close(lockDescriptor); lockDescriptor = -1 }
        if let onFinish { onFinish() } else { CFRunLoopStop(CFRunLoopGetMain()) }
    }
}
