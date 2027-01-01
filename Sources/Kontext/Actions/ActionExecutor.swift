import AppKit
import Darwin
import Foundation
import KontextCore

enum ActionExecutorError: Error, Equatable, Sendable {
    case noTargets
    case targetNotFound
    case vsCodeNotInstalled
    case destinationNotFound
    case destinationNotDirectory
    case templateNotFound
    case creationFailed
    case launchFailed
}

enum ActionExecutionFailure: Equatable, Sendable {
    case vsCodeNotInstalled
    case vsCodeLaunchFailed
    case targetUnavailable
    case destinationUnavailable
    case templateNotFound
    case fileCreationFailed
}

enum ActionExecutionOutcome: Equatable, Sendable {
    case ignored
    case succeeded
    case failed(ActionExecutionFailure)
}

protocol ExternalAppLaunching: Sendable {
    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws
}

struct SystemExternalAppLauncher: ExternalAppLaunching {
    private enum OpenCommandResult {
        case succeeded
        case failed
        case timedOut
        case cancelled
    }

    private final class OpenCommandState: @unchecked Sendable {
        enum AbortReason {
            case timedOut
            case cancelled
        }

        private enum Phase {
            case notStarted
            case launching
            case running(pid: pid_t)
            case terminated
            case launchFailed
        }

        private enum TerminationStage {
            case none
            case sentSIGTERM
            case sentSIGKILL
        }

        private let lock = NSLock()
        private let timeout: TimeInterval
        private let killGracePeriod: TimeInterval
        private var process: Process?
        private var phase: Phase = .notStarted
        private var abortReason: AbortReason?
        private var terminationStage: TerminationStage = .none
        private var finished = false
        private var continuation: CheckedContinuation<OpenCommandResult, Never>?
        private var timeoutTimer: DispatchSourceTimer?
        private var killGraceTimer: DispatchSourceTimer?

        init(process: Process, timeout: TimeInterval, killGracePeriod: TimeInterval) {
            self.process = process
            self.timeout = max(0, timeout.isFinite ? timeout : 0)
            self.killGracePeriod = max(0, killGracePeriod.isFinite ? killGracePeriod : 0)
        }

        func beginLaunch(continuation: CheckedContinuation<OpenCommandResult, Never>) -> Bool {
            let earlyCompletion: (CheckedContinuation<OpenCommandResult, Never>, OpenCommandResult, Process?)? = lock.withLock {
                if let abortReason {
                    let clearedProcess = finishLocked()
                    return (continuation, Self.result(for: abortReason), clearedProcess)
                }
                self.continuation = continuation
                self.phase = .launching
                return nil
            }
            if let (continuation, result, clearedProcess) = earlyCompletion {
                clearedProcess?.terminationHandler = nil
                continuation.resume(returning: result)
                return false
            }
            return true
        }

        func handleLaunchSucceeded(pid: pid_t) {
            let processToTerminate: Process? = lock.withLock {
                guard case .launching = phase, !finished else {
                    return nil
                }
                phase = .running(pid: pid)
                if abortReason != nil {
                    return startTerminationLocked()
                }
                armTimeoutTimerLocked()
                return nil
            }
            processToTerminate?.terminate()
        }

        func handleLaunchFailed() {
            let completion: (CheckedContinuation<OpenCommandResult, Never>, OpenCommandResult, Process?)? = lock.withLock {
                guard !finished else {
                    return nil
                }
                phase = .launchFailed
                let result = abortReason.map(Self.result(for:)) ?? .failed
                guard let continuation = self.continuation else {
                    _ = finishLocked()
                    return nil
                }
                let clearedProcess = finishLocked()
                return (continuation, result, clearedProcess)
            }
            if let (continuation, result, clearedProcess) = completion {
                clearedProcess?.terminationHandler = nil
                continuation.resume(returning: result)
            }
        }

        func requestAbort(_ reason: AbortReason) {
            let processToTerminate: Process? = lock.withLock {
                guard !finished else {
                    return nil
                }
                if abortReason == nil || reason == .cancelled {
                    abortReason = reason
                }
                cancelTimeoutTimerLocked()
                guard case .running = phase else {
                    return nil
                }
                return startTerminationLocked()
            }
            processToTerminate?.terminate()
        }

        func handleProcessTerminated(succeeded: Bool) {
            let completion: (CheckedContinuation<OpenCommandResult, Never>, OpenCommandResult, Process?)? = lock.withLock {
                guard !finished else {
                    return nil
                }
                phase = .terminated
                let result: OpenCommandResult = if let abortReason {
                    Self.result(for: abortReason)
                } else {
                    succeeded ? .succeeded : .failed
                }
                guard let continuation = self.continuation else {
                    _ = finishLocked()
                    return nil
                }
                let clearedProcess = finishLocked()
                return (continuation, result, clearedProcess)
            }
            if let (continuation, result, clearedProcess) = completion {
                clearedProcess?.terminationHandler = nil
                continuation.resume(returning: result)
            }
        }

        private func handleKillGraceExpired(expectedStage: TerminationStage) {
            let completion: (CheckedContinuation<OpenCommandResult, Never>, OpenCommandResult, Process?)? = lock.withLock {
                guard !finished,
                      terminationStage == expectedStage,
                      case .running(let pid) = phase else {
                    return nil
                }
                switch expectedStage {
                case .none:
                    return nil
                case .sentSIGTERM:
                    terminationStage = .sentSIGKILL
                    cancelKillGraceTimerLocked()
                    if let process, process.isRunning, pid > 0 {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                    // Give Foundation.Process a bounded window to reap the killed child so the
                    // PID is gone before returning, without hanging if the child is unkillable.
                    armKillGraceTimerLocked(
                        delay: max(killGracePeriod, 0.5),
                        expectedStage: .sentSIGKILL
                    )
                    return nil
                case .sentSIGKILL:
                    let result = Self.result(for: abortReason ?? .timedOut)
                    guard let continuation = self.continuation else {
                        _ = finishLocked()
                        return nil
                    }
                    let clearedProcess = finishLocked()
                    return (continuation, result, clearedProcess)
                }
            }
            if let (continuation, result, clearedProcess) = completion {
                clearedProcess?.terminationHandler = nil
                continuation.resume(returning: result)
            }
        }

        private func startTerminationLocked() -> Process? {
            guard terminationStage == .none, let process else {
                return nil
            }
            terminationStage = .sentSIGTERM
            cancelTimeoutTimerLocked()
            armKillGraceTimerLocked(delay: killGracePeriod, expectedStage: .sentSIGTERM)
            return process
        }

        private func armTimeoutTimerLocked() {
            cancelTimeoutTimerLocked()
            timeoutTimer = makeTimer(delay: timeout) { [weak self] in
                self?.requestAbort(.timedOut)
            }
        }

        private func armKillGraceTimerLocked(
            delay: TimeInterval,
            expectedStage: TerminationStage
        ) {
            cancelKillGraceTimerLocked()
            killGraceTimer = makeTimer(delay: delay) { [weak self] in
                self?.handleKillGraceExpired(expectedStage: expectedStage)
            }
        }

        private func cancelTimeoutTimerLocked() {
            timeoutTimer?.cancel()
            timeoutTimer = nil
        }

        private func cancelKillGraceTimerLocked() {
            killGraceTimer?.cancel()
            killGraceTimer = nil
        }

        private func finishLocked() -> Process? {
            finished = true
            cancelTimeoutTimerLocked()
            cancelKillGraceTimerLocked()
            continuation = nil
            let clearedProcess = process
            process = nil
            return clearedProcess
        }

        private func makeTimer(
            delay: TimeInterval,
            handler: @escaping @Sendable () -> Void
        ) -> DispatchSourceTimer {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + delay, leeway: .milliseconds(1))
            timer.setEventHandler(handler: handler)
            timer.resume()
            return timer
        }

        private static func result(for reason: AbortReason) -> OpenCommandResult {
            switch reason {
            case .timedOut:
                .timedOut
            case .cancelled:
                .cancelled
            }
        }
    }

    static let defaultOpenTimeout: TimeInterval = 15
    static let defaultKillGracePeriod: TimeInterval = 0.5

    private let openExecutableURL: URL
    private let openTimeout: TimeInterval
    private let killGracePeriod: TimeInterval
    private let environmentProvider: @Sendable () -> [String: String]
    private let workspaceFallback: @Sendable (URL, [URL], [String: String]) async throws -> Void

    init(
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        openTimeout: TimeInterval = defaultOpenTimeout,
        killGracePeriod: TimeInterval = defaultKillGracePeriod,
        environmentProvider: @escaping @Sendable () -> [String: String] = {
            ProcessInfo.processInfo.environment
        },
        workspaceFallback: @escaping @Sendable (URL, [URL], [String: String]) async throws -> Void =
            SystemExternalAppLauncher.openViaWorkspace
    ) {
        self.openExecutableURL = openExecutableURL
        self.openTimeout = openTimeout
        self.killGracePeriod = killGracePeriod
        self.environmentProvider = environmentProvider
        self.workspaceFallback = workspaceFallback
    }

    private var launchEnvironment: [String: String] {
        var environment = environmentProvider()
        // Electron apps (including VS Code) exit immediately as plain Node if
        // launched with ELECTRON_RUN_AS_NODE inherited from a developer host.
        environment.removeValue(forKey: "ELECTRON_RUN_AS_NODE")
        return environment
    }

    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws {
        try Task.checkCancellation()
        let environment = launchEnvironment
        switch await runOpenCommand(
            bundleIdentifier: bundleIdentifier,
            targetURLs: targetURLs,
            environment: environment
        ) {
        case .succeeded:
            return
        case .cancelled:
            throw CancellationError()
        case .timedOut:
            throw ActionExecutorError.launchFailed
        case .failed:
            try Task.checkCancellation()
            try await workspaceFallback(applicationURL, targetURLs, environment)
        }
    }

    private func runOpenCommand(
        bundleIdentifier: String,
        targetURLs: [URL],
        environment: [String: String]
    ) async -> OpenCommandResult {
        let process = Process()
        process.executableURL = openExecutableURL
        process.arguments = ["-b", bundleIdentifier] + targetURLs.map(\.path)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let state = OpenCommandState(
            process: process,
            timeout: openTimeout,
            killGracePeriod: killGracePeriod
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard state.beginLaunch(continuation: continuation) else {
                    return
                }
                process.terminationHandler = { terminated in
                    let succeeded = terminated.terminationReason == .exit && terminated.terminationStatus == 0
                    state.handleProcessTerminated(succeeded: succeeded)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    state.handleLaunchFailed()
                    return
                }
                state.handleLaunchSucceeded(pid: process.processIdentifier)
            }
        } onCancel: {
            state.requestAbort(.cancelled)
        }
    }

    private static func openViaWorkspace(
        applicationURL: URL,
        targetURLs: [URL],
        environment: [String: String]
    ) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.environment = environment
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open(
                targetURLs,
                withApplicationAt: applicationURL,
                configuration: configuration
            ) { _, error in
                if error != nil {
                    continuation.resume(throwing: ActionExecutorError.launchFailed)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

protocol FileRevealing: Sendable {
    func reveal(_ urls: [URL])
}

struct SystemFileRevealer: FileRevealing {
    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

protocol TemplateCatalogProviding: Sendable {
    func templates(in directory: URL) -> [FileTemplate]
}

struct SystemTemplateCatalog: TemplateCatalogProviding, @unchecked Sendable {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func templates(in directory: URL) -> [FileTemplate] {
        FileTemplateCatalog.loadTemplates(
            templatesDirectory: directory,
            fileManager: fileManager
        )
    }
}

final class ActionExecutor: @unchecked Sendable {
    struct ExclusiveFilePublisher: Sendable {
        /// Returns `0` on success or a POSIX `errno` code on failure.
        let renameExclusive: @Sendable (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
        /// Returns `0` on success or a POSIX `errno` code on failure.
        let link: @Sendable (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
        /// Flushes a fallback destination descriptor before close; returns `0` or a POSIX `errno` code.
        let syncFile: @Sendable (Int32) -> Int32
        /// Closes a fallback destination descriptor; returns `0` or a POSIX `errno` code.
        let closeFile: @Sendable (Int32) -> Int32

        init(
            renameExclusive: @escaping @Sendable (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32,
            link: @escaping @Sendable (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32,
            syncFile: @escaping @Sendable (Int32) -> Int32 = Self.systemSyncFile,
            closeFile: @escaping @Sendable (Int32) -> Int32 = Self.systemCloseFile
        ) {
            self.renameExclusive = renameExclusive
            self.link = link
            self.syncFile = syncFile
            self.closeFile = closeFile
        }

        static let systemSyncFile: @Sendable (Int32) -> Int32 = { fd in
            Darwin.fsync(fd) == 0 ? 0 : errno
        }

        static let systemCloseFile: @Sendable (Int32) -> Int32 = { fd in
            Darwin.close(fd) == 0 ? 0 : errno
        }

        static let system = ExclusiveFilePublisher(
            renameExclusive: { directoryFD, fromPath, toPath in
                Darwin.renameatx_np(
                    directoryFD,
                    fromPath,
                    directoryFD,
                    toPath,
                    UInt32(RENAME_EXCL)
                ) == 0 ? 0 : errno
            },
            link: { directoryFD, fromPath, toPath in
                Darwin.linkat(directoryFD, fromPath, directoryFD, toPath, 0) == 0 ? 0 : errno
            }
        )
    }

    private let vsCodeLocator: any VSCodeLocating
    private let launcher: any ExternalAppLaunching
    private let fileRevealer: any FileRevealing
    private let fileManager: FileManager
    private let templateCatalog: any TemplateCatalogProviding
    private let templatesDirectoryURL: URL
    private let beforeCreateCandidate: @Sendable (URL) -> Void
    private let writeChunk: @Sendable (Int32, UnsafeRawPointer, Int) -> Int
    private let exclusivePublisher: ExclusiveFilePublisher

    init(
        vsCodeLocator: any VSCodeLocating = VSCodeLocator(),
        launcher: any ExternalAppLaunching = SystemExternalAppLauncher(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        fileManager: FileManager = .default,
        templateCatalog: (any TemplateCatalogProviding)? = nil,
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(
            in: KontextConstants.hostSupportDirectoryURL()
        ),
        beforeCreateCandidate: @escaping @Sendable (URL) -> Void = { _ in },
        writeChunk: @escaping @Sendable (Int32, UnsafeRawPointer, Int) -> Int = { fd, buffer, count in
            Darwin.write(fd, buffer, count)
        },
        exclusivePublisher: ExclusiveFilePublisher = .system
    ) {
        self.vsCodeLocator = vsCodeLocator
        self.launcher = launcher
        self.fileRevealer = fileRevealer
        self.fileManager = fileManager
        self.templateCatalog = templateCatalog ?? SystemTemplateCatalog(fileManager: fileManager)
        self.templatesDirectoryURL = templatesDirectoryURL
        self.beforeCreateCandidate = beforeCreateCandidate
        self.writeChunk = writeChunk
        self.exclusivePublisher = exclusivePublisher
    }

    func openInVSCode(targets: [URL]) async throws {
        guard !targets.isEmpty else {
            throw ActionExecutorError.noTargets
        }

        let standardizedTargets = targets.map(\.standardizedFileURL)
        for target in standardizedTargets {
            guard target.isFileURL, fileManager.fileExists(atPath: target.path) else {
                throw ActionExecutorError.targetNotFound
            }
        }

        guard let applicationURL = vsCodeLocator.locateVSCode() else {
            throw ActionExecutorError.vsCodeNotInstalled
        }

        try await launcher.launchVSCode(
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier,
            applicationURL: applicationURL,
            targetURLs: standardizedTargets
        )
    }

    @discardableResult
    func createFile(destination: URL, templateID: String) throws -> URL {
        let directory = destination.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            throw ActionExecutorError.destinationNotFound
        }
        guard isDirectory.boolValue else {
            throw ActionExecutorError.destinationNotDirectory
        }

        let resolvedTemplate = Self.resolveTemplate(
            templateID: templateID,
            in: FileTemplateCatalog.builtInTemplates
        ) ?? Self.resolveTemplate(
            templateID: templateID,
            in: templateCatalog.templates(in: templatesDirectoryURL)
        )
        guard let template = resolvedTemplate else {
            throw ActionExecutorError.templateNotFound
        }

        let createdURL = try createUniqueFile(for: template, in: directory)
        fileRevealer.reveal([createdURL])
        return createdURL
    }

    private static let maximumCollisionRetries = 100
    private static let copyBufferSize = 64 * 1024

    private enum PublishResult {
        case published
        case alreadyExists
        case unsupported
        case failed
    }

    private enum ExclusiveOpenResult {
        case opened(Int32)
        case alreadyExists
        case failed
    }

    private func createUniqueFile(for template: FileTemplate, in directory: URL) throws -> URL {
        let sourceFD: Int32?
        if template.isBuiltIn {
            sourceFD = nil
        } else if let sourceURL = template.sourceURL {
            sourceFD = try Self.openSourceRegularFile(at: sourceURL)
        } else {
            throw ActionExecutorError.creationFailed
        }
        defer {
            if let sourceFD {
                _ = Darwin.close(sourceFD)
            }
        }

        let directoryFD = Self.openDirectory(at: directory)
        guard directoryFD >= 0 else {
            throw ActionExecutorError.creationFailed
        }
        defer {
            _ = Darwin.close(directoryFD)
        }

        let (existingNames, caseSensitive) = existingEntryNames(in: directory)
        var index = FileTemplateCatalog.nextAvailableIndex(
            baseName: template.baseName,
            fileExtension: template.fileExtension,
            startingAt: 1,
            existingNames: existingNames,
            caseSensitive: caseSensitive
        )

        let tempName = ".kontext-new-\(UUID().uuidString).tmp"
        guard case .opened(let tempFD) = Self.openExclusiveFile(in: directoryFD, named: tempName) else {
            throw ActionExecutorError.creationFailed
        }
        var tempCleanedUp = false
        defer {
            if !tempCleanedUp {
                _ = Self.unlinkEntry(at: tempName, in: directoryFD)
            }
        }

        if let sourceFD, !copyBytes(from: sourceFD, to: tempFD) {
            _ = Darwin.close(tempFD)
            throw ActionExecutorError.creationFailed
        }
        if Self.isTaskCancelled {
            _ = Darwin.close(tempFD)
            throw ActionExecutorError.creationFailed
        }
        if !Self.setStandardFilePermissions(on: tempFD) {
            _ = Darwin.close(tempFD)
            throw ActionExecutorError.creationFailed
        }

        if Darwin.close(tempFD) != 0 && errno != EINTR {
            throw ActionExecutorError.creationFailed
        }

        var useDirectExclusiveFallback = false
        var collisionRetries = 0
        while true {
            if Self.isTaskCancelled {
                throw ActionExecutorError.creationFailed
            }
            let candidate = FileTemplateCatalog.candidateURL(
                in: directory,
                baseName: template.baseName,
                fileExtension: template.fileExtension,
                index: index
            )
            let candidateName = FileTemplateCatalog.candidateName(
                baseName: template.baseName,
                fileExtension: template.fileExtension,
                index: index
            )
            beforeCreateCandidate(candidate)

            let result: PublishResult
            if useDirectExclusiveFallback {
                result = createExclusiveFallback(
                    in: directoryFD,
                    named: candidateName,
                    sourceFD: sourceFD
                )
            } else {
                switch publishExclusive(in: directoryFD, from: tempName, to: candidateName) {
                case .published:
                    result = .published
                case .alreadyExists:
                    result = .alreadyExists
                case .unsupported:
                    useDirectExclusiveFallback = true
                    _ = Self.unlinkEntry(at: tempName, in: directoryFD)
                    tempCleanedUp = true
                    result = createExclusiveFallback(
                        in: directoryFD,
                        named: candidateName,
                        sourceFD: sourceFD
                    )
                case .failed:
                    result = .failed
                }
            }

            switch result {
            case .published:
                return candidate
            case .alreadyExists:
                collisionRetries += 1
                if collisionRetries > Self.maximumCollisionRetries {
                    throw ActionExecutorError.creationFailed
                }
                index = FileTemplateCatalog.nextAvailableIndex(
                    baseName: template.baseName,
                    fileExtension: template.fileExtension,
                    startingAt: index + 1,
                    existingNames: existingNames,
                    caseSensitive: caseSensitive
                )
            case .unsupported, .failed:
                throw ActionExecutorError.creationFailed
            }
        }
    }

    private func existingEntryNames(in directory: URL) -> (names: Set<String>, caseSensitive: Bool) {
        let caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? true
        guard let entries = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return ([], caseSensitive)
        }
        if caseSensitive {
            return (Set(entries), true)
        }
        return (Set(entries.map { $0.lowercased() }), false)
    }

    private static func openSourceRegularFile(at url: URL) throws -> Int32 {
        let fd: Int32 = url.path.withCString { path in
            while true {
                let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if descriptor >= 0 || errno != EINTR {
                    return descriptor
                }
            }
        }
        guard fd >= 0 else {
            throw ActionExecutorError.creationFailed
        }

        var fileStat = stat()
        guard Darwin.fstat(fd, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            throw ActionExecutorError.creationFailed
        }
        return fd
    }

    private static func openDirectory(at url: URL) -> Int32 {
        url.path.withCString { path in
            while true {
                let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                if descriptor >= 0 {
                    return descriptor
                }
                if errno != EINTR {
                    return -1
                }
            }
        }
    }

    private static func openExclusiveFile(in directoryFD: Int32, named name: String) -> ExclusiveOpenResult {
        name.withCString { path in
            while true {
                let descriptor = Darwin.openat(
                    directoryFD,
                    path,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                    mode_t(0o644)
                )
                if descriptor >= 0 {
                    return .opened(descriptor)
                }
                let code = errno
                if code == EINTR {
                    continue
                }
                if code == EEXIST {
                    return .alreadyExists
                }
                return .failed
            }
        }
    }

    private static func setStandardFilePermissions(on fd: Int32) -> Bool {
        while true {
            if Darwin.fchmod(fd, mode_t(0o644)) == 0 {
                return true
            }
            let code = errno
            if code == EINTR {
                continue
            }
            return code == ENOTSUP
        }
    }

    private static var isTaskCancelled: Bool {
        withUnsafeCurrentTask { $0?.isCancelled ?? false }
    }

    private func publishExclusive(
        in directoryFD: Int32,
        from tempName: String,
        to destinationName: String
    ) -> PublishResult {
        tempName.withCString { fromPath in
            destinationName.withCString { toPath in
                while true {
                    let code = exclusivePublisher.renameExclusive(directoryFD, fromPath, toPath)
                    if code == 0 {
                        return .published
                    }
                    if code == EINTR {
                        continue
                    }
                    if code == EEXIST {
                        return .alreadyExists
                    }
                    if code == ENOTSUP {
                        return linkExclusive(in: directoryFD, fromPath: fromPath, toPath: toPath)
                    }
                    return .failed
                }
            }
        }
    }

    private func linkExclusive(
        in directoryFD: Int32,
        fromPath: UnsafePointer<CChar>,
        toPath: UnsafePointer<CChar>
    ) -> PublishResult {
        while true {
            let code = exclusivePublisher.link(directoryFD, fromPath, toPath)
            if code == 0 {
                return .published
            }
            if code == EINTR {
                continue
            }
            if code == EEXIST {
                return .alreadyExists
            }
            if code == ENOTSUP {
                return .unsupported
            }
            return .failed
        }
    }

    private func createExclusiveFallback(
        in directoryFD: Int32,
        named destinationName: String,
        sourceFD: Int32?
    ) -> PublishResult {
        let destinationFD: Int32
        switch Self.openExclusiveFile(in: directoryFD, named: destinationName) {
        case .opened(let fd):
            destinationFD = fd
        case .alreadyExists:
            return .alreadyExists
        case .failed:
            return .failed
        }

        var createdStat = stat()
        let hasCreatedIdentity = Darwin.fstat(destinationFD, &createdStat) == 0
        var shouldCleanup = true
        var isClosed = false

        defer {
            if shouldCleanup && hasCreatedIdentity {
                // Verify device/inode while destinationFD is still open so we never unlink a foreign file.
                Self.unlinkIfMatching(
                    destinationName,
                    in: directoryFD,
                    expectedDevice: createdStat.st_dev,
                    expectedInode: createdStat.st_ino
                )
            }
            if !isClosed {
                _ = Darwin.close(destinationFD)
            }
        }

        if let sourceFD {
            guard Darwin.lseek(sourceFD, 0, SEEK_SET) == 0 else {
                return .failed
            }
            guard copyBytes(from: sourceFD, to: destinationFD) else {
                return .failed
            }
        }

        if Self.isTaskCancelled {
            return .failed
        }

        guard Self.setStandardFilePermissions(on: destinationFD) else {
            return .failed
        }

        guard syncDestinationFile(destinationFD) else {
            return .failed
        }

        // Disable cleanup before closing so unlinkIfMatching never runs after destinationFD
        // stops pinning the inode.
        shouldCleanup = false
        isClosed = true
        let closeCode = exclusivePublisher.closeFile(destinationFD)
        if closeCode != 0 && closeCode != EINTR {
            return .failed
        }

        return .published
    }

    private func syncDestinationFile(_ fd: Int32) -> Bool {
        while true {
            let code = exclusivePublisher.syncFile(fd)
            if code == 0 {
                return true
            }
            if code == EINTR {
                continue
            }
            return code == ENOTSUP || code == EINVAL
        }
    }

    private static func unlinkIfMatching(
        _ name: String,
        in directoryFD: Int32,
        expectedDevice: dev_t,
        expectedInode: ino_t
    ) {
        name.withCString { path in
            var currentStat = stat()
            guard Darwin.fstatat(directoryFD, path, &currentStat, AT_SYMLINK_NOFOLLOW) == 0,
                  currentStat.st_dev == expectedDevice,
                  currentStat.st_ino == expectedInode else {
                return
            }
            _ = Darwin.unlinkat(directoryFD, path, 0)
        }
    }

    private func copyBytes(from sourceFD: Int32, to destinationFD: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: Self.copyBufferSize)
        return buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return false
            }
            while true {
                if Self.isTaskCancelled {
                    return false
                }
                let bytesRead = Darwin.read(sourceFD, baseAddress, rawBuffer.count)
                if bytesRead == 0 {
                    return true
                }
                if bytesRead < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }

                var offset = 0
                while offset < bytesRead {
                    if Self.isTaskCancelled {
                        return false
                    }
                    let written = writeChunk(
                        destinationFD,
                        baseAddress.advanced(by: offset),
                        bytesRead - offset
                    )
                    if written < 0 {
                        if errno == EINTR {
                            continue
                        }
                        return false
                    }
                    if written == 0 {
                        return false
                    }
                    offset += written
                }
            }
        }
    }

    @discardableResult
    private static func unlinkEntry(at name: String, in directoryFD: Int32) -> Int32 {
        name.withCString { Darwin.unlinkat(directoryFD, $0, 0) }
    }

    @discardableResult
    func execute(_ command: KontextCommand) async -> ActionExecutionOutcome {
        switch command.action {
        case .copyPath:
            return .ignored
        case .openInVSCode:
            do {
                try await openInVSCode(targets: command.targets)
                return .succeeded
            } catch let error as ActionExecutorError {
                return .failed(Self.failure(for: error))
            } catch {
                return .failed(.vsCodeLaunchFailed)
            }
        case .createFile:
            guard command.targets.count == 1, let destination = command.targets.first else {
                return .ignored
            }
            let templateID = command.templateID
                ?? FileTemplateCatalog.builtInTemplates.first?.id
                ?? "txt"
            do {
                _ = try createFile(destination: destination, templateID: templateID)
                return .succeeded
            } catch let error as ActionExecutorError {
                return .failed(Self.failure(for: error))
            } catch {
                return .failed(.fileCreationFailed)
            }
        }
    }

    private static func failure(for error: ActionExecutorError) -> ActionExecutionFailure {
        switch error {
        case .vsCodeNotInstalled:
            return .vsCodeNotInstalled
        case .launchFailed:
            return .vsCodeLaunchFailed
        case .noTargets, .targetNotFound:
            return .targetUnavailable
        case .destinationNotFound, .destinationNotDirectory:
            return .destinationUnavailable
        case .templateNotFound:
            return .templateNotFound
        case .creationFailed:
            return .fileCreationFailed
        }
    }

    private static func resolveTemplate(templateID: String, in templates: [FileTemplate]) -> FileTemplate? {
        if let match = FileTemplateCatalog.template(withID: templateID, in: templates) {
            return match
        }
        if templateID.hasPrefix(FileTemplateCatalog.customIDPrefix) {
            return nil
        }
        let normalized = templateID.hasPrefix(".") ? String(templateID.dropFirst()) : templateID
        if normalized != templateID,
           let match = FileTemplateCatalog.template(withID: normalized, in: templates) {
            return match
        }
        return templates.first { $0.fileName == templateID || $0.fileName == normalized }
    }
}
