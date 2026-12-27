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
    }

    private final class OpenCommandState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var timedOut = false
        private var continuation: CheckedContinuation<OpenCommandResult, Never>?
        private var timer: DispatchSourceTimer?

        func start(
            continuation: CheckedContinuation<OpenCommandResult, Never>,
            timeout: TimeInterval,
            onTimeout: @escaping @Sendable () -> Void
        ) {
            lock.withLock {
                self.continuation = continuation
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    let shouldTimeout = self.lock.withLock { () -> Bool in
                        guard !self.finished else { return false }
                        self.timedOut = true
                        return true
                    }
                    if shouldTimeout {
                        onTimeout()
                    }
                }
                self.timer = timer
                timer.resume()
            }
        }

        func finish(with result: OpenCommandResult) {
            let resumed: CheckedContinuation<OpenCommandResult, Never>? = lock.withLock {
                guard !finished else { return nil }
                finished = true
                timer?.cancel()
                timer = nil
                let continuation = self.continuation
                self.continuation = nil
                return continuation
            }
            resumed?.resume(returning: result)
        }

        var didTimeOut: Bool {
            lock.withLock { timedOut }
        }
    }

    static let defaultOpenTimeout: TimeInterval = 15
    static let defaultKillGracePeriod: TimeInterval = 0.5

    private let openExecutableURL: URL
    private let openTimeout: TimeInterval
    private let killGracePeriod: TimeInterval

    init(
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        openTimeout: TimeInterval = defaultOpenTimeout,
        killGracePeriod: TimeInterval = defaultKillGracePeriod
    ) {
        self.openExecutableURL = openExecutableURL
        self.openTimeout = openTimeout
        self.killGracePeriod = killGracePeriod
    }

    private static var launchEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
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
        switch await runOpenCommand(bundleIdentifier: bundleIdentifier, targetURLs: targetURLs) {
        case .succeeded:
            return
        case .timedOut:
            throw ActionExecutorError.launchFailed
        case .failed:
            try await openViaWorkspace(applicationURL: applicationURL, targetURLs: targetURLs)
        }
    }

    private func runOpenCommand(
        bundleIdentifier: String,
        targetURLs: [URL]
    ) async -> OpenCommandResult {
        let process = Process()
        process.executableURL = openExecutableURL
        process.arguments = ["-b", bundleIdentifier] + targetURLs.map(\.path)
        process.environment = Self.launchEnvironment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let state = OpenCommandState()
        let timeout = openTimeout
        let killGrace = killGracePeriod

        return await withCheckedContinuation { continuation in
            state.start(continuation: continuation, timeout: timeout) {
                if process.isRunning {
                    process.terminate()
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killGrace) {
                    if process.isRunning {
                        let pid = process.processIdentifier
                        if pid > 0 {
                            _ = Darwin.kill(pid, SIGKILL)
                        }
                    }
                    state.finish(with: .timedOut)
                }
            }
            process.terminationHandler = { terminated in
                let result: OpenCommandResult = if state.didTimeOut {
                    .timedOut
                } else {
                    terminated.terminationStatus == 0 ? .succeeded : .failed
                }
                state.finish(with: result)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                state.finish(with: .failed)
            }
        }
    }

    private func openViaWorkspace(applicationURL: URL, targetURLs: [URL]) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.environment = Self.launchEnvironment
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
    private let vsCodeLocator: any VSCodeLocating
    private let launcher: any ExternalAppLaunching
    private let fileRevealer: any FileRevealing
    private let fileManager: FileManager
    private let templateCatalog: any TemplateCatalogProviding
    private let templatesDirectoryURL: URL
    private let beforeCreateCandidate: @Sendable (URL) -> Void
    private let writeChunk: @Sendable (Int32, UnsafeRawPointer, Int) -> Int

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
        }
    ) {
        self.vsCodeLocator = vsCodeLocator
        self.launcher = launcher
        self.fileRevealer = fileRevealer
        self.fileManager = fileManager
        self.templateCatalog = templateCatalog ?? SystemTemplateCatalog(fileManager: fileManager)
        self.templatesDirectoryURL = templatesDirectoryURL
        self.beforeCreateCandidate = beforeCreateCandidate
        self.writeChunk = writeChunk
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
        let tempFD = Self.openExclusiveFile(in: directoryFD, named: tempName)
        guard tempFD >= 0 else {
            throw ActionExecutorError.creationFailed
        }
        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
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
        if Darwin.fchmod(tempFD, mode_t(0o644)) != 0 {
            _ = Darwin.close(tempFD)
            throw ActionExecutorError.creationFailed
        }

        if Darwin.close(tempFD) != 0 && errno != EINTR {
            throw ActionExecutorError.creationFailed
        }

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

            switch Self.publishExclusive(in: directoryFD, from: tempName, to: candidateName) {
            case .published:
                shouldRemoveTemp = false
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
            case .failed:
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

    private static func openExclusiveFile(in directoryFD: Int32, named name: String) -> Int32 {
        name.withCString { path in
            while true {
                let descriptor = Darwin.openat(
                    directoryFD,
                    path,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                    mode_t(0o644)
                )
                if descriptor >= 0 {
                    return descriptor
                }
                if errno != EINTR {
                    return -1
                }
            }
        }
    }

    private static var isTaskCancelled: Bool {
        withUnsafeCurrentTask { $0?.isCancelled ?? false }
    }

    private static func publishExclusive(
        in directoryFD: Int32,
        from tempName: String,
        to destinationName: String
    ) -> PublishResult {
        tempName.withCString { fromPath in
            destinationName.withCString { toPath in
                while true {
                    if Darwin.renameatx_np(
                        directoryFD,
                        fromPath,
                        directoryFD,
                        toPath,
                        UInt32(RENAME_EXCL)
                    ) == 0 {
                        return .published
                    }
                    let code = errno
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

    private static func linkExclusive(
        in directoryFD: Int32,
        fromPath: UnsafePointer<CChar>,
        toPath: UnsafePointer<CChar>
    ) -> PublishResult {
        while true {
            if Darwin.linkat(directoryFD, fromPath, directoryFD, toPath, 0) == 0 {
                return .published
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
