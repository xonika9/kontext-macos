import AppKit
import Darwin
import Foundation
import KontextCore

struct ProcessResult: Equatable, Sendable {
    let exitCode: Int32
    let standardOutput: String

    init(exitCode: Int32, standardOutput: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
    }
}

protocol ProcessRunning: Sendable {
    func run(executablePath: String, arguments: [String]) throws -> ProcessResult
}

enum SystemProcessRunnerError: Error, Equatable, Sendable, LocalizedError {
    case timedOut
    case outputTooLarge

    var errorDescription: String? {
        appLocalized(
            "finderExtension.error.registrationFailed",
            fallback: "Couldn't register the Finder extension."
        )
    }
}

private final class PipeDrainState: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var buffer = Data()
    private var cancelled = false
    private var exceededLimit = false

    init(maxBytes: Int) {
        self.maxBytes = max(0, maxBytes)
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    var didExceedLimit: Bool {
        lock.withLock { exceededLimit }
    }

    func markCancelled() {
        lock.withLock { cancelled = true }
    }

    @discardableResult
    func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard !bytes.isEmpty else {
            return true
        }
        return lock.withLock {
            if cancelled || exceededLimit {
                return false
            }
            if bytes.count > maxBytes - buffer.count {
                exceededLimit = true
                cancelled = true
                buffer.removeAll(keepingCapacity: false)
                return false
            }
            buffer.append(bytes.bindMemory(to: UInt8.self))
            return true
        }
    }

    func snapshotData() -> Data {
        lock.withLock { buffer }
    }
}

struct SystemProcessRunner: ProcessRunning {
    static let defaultTimeout: TimeInterval = 15
    static let defaultTerminationGracePeriod: TimeInterval = 0.25
    static let defaultMaxOutputBytes = 1 * 1024 * 1024

    let timeout: TimeInterval
    let terminationGracePeriod: TimeInterval
    let maxOutputBytes: Int

    init(
        timeout: TimeInterval = SystemProcessRunner.defaultTimeout,
        terminationGracePeriod: TimeInterval = SystemProcessRunner.defaultTerminationGracePeriod,
        maxOutputBytes: Int = SystemProcessRunner.defaultMaxOutputBytes
    ) {
        self.timeout = max(0.01, timeout)
        self.terminationGracePeriod = max(0.01, terminationGracePeriod)
        self.maxOutputBytes = max(0, maxOutputBytes)
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let outputPipe = Pipe()
        let readHandle = outputPipe.fileHandleForReading
        let writeHandle = outputPipe.fileHandleForWriting
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        let wakeSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
            wakeSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? writeHandle.close()
            try? readHandle.close()
            throw error
        }

        try? writeHandle.close()

        let readFD = readHandle.fileDescriptor
        let currentFlags = Darwin.fcntl(readFD, F_GETFL)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let drainState = PipeDrainState(maxBytes: maxOutputBytes)
        let readFinishedSemaphore = DispatchSemaphore(value: 0)
        let ioQueue = DispatchQueue(
            label: "dev.gotacat.Kontext.process-pipe-drain",
            qos: .utility
        )
        let readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: ioQueue)

        readSource.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while !drainState.isCancelled {
                let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                    guard let baseAddress = rawBuffer.baseAddress else {
                        return 0
                    }
                    return Darwin.read(readFD, baseAddress, rawBuffer.count)
                }
                if bytesRead > 0 {
                    let accepted = chunk.withUnsafeBytes { rawBuffer in
                        drainState.append(UnsafeRawBufferPointer(rebasing: rawBuffer.prefix(bytesRead)))
                    }
                    if !accepted {
                        readSource.cancel()
                        wakeSemaphore.signal()
                        return
                    }
                    continue
                }
                if bytesRead == 0 {
                    readSource.cancel()
                    return
                }
                if errno == EINTR {
                    continue
                }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                readSource.cancel()
                return
            }
        }

        readSource.setCancelHandler {
            try? readHandle.close()
            readFinishedSemaphore.signal()
        }

        readSource.resume()

        let deadline = DispatchTime.now() + timeout
        let waitResult = wakeSemaphore.wait(timeout: deadline)

        if drainState.didExceedLimit {
            terminateChildProcess(process, exitSemaphore: exitSemaphore)
            drainState.markCancelled()
            readSource.cancel()
            readFinishedSemaphore.wait()
            throw SystemProcessRunnerError.outputTooLarge
        }

        if waitResult == .timedOut {
            terminateChildProcess(process, exitSemaphore: exitSemaphore)
            drainState.markCancelled()
            readSource.cancel()
            readFinishedSemaphore.wait()
            throw SystemProcessRunnerError.timedOut
        }

        let readWaitResult = readFinishedSemaphore.wait(timeout: deadline)
        if drainState.didExceedLimit {
            terminateChildProcess(process, exitSemaphore: exitSemaphore)
            drainState.markCancelled()
            readSource.cancel()
            if readWaitResult == .timedOut {
                readFinishedSemaphore.wait()
            }
            throw SystemProcessRunnerError.outputTooLarge
        }

        if readWaitResult == .timedOut {
            drainState.markCancelled()
            readSource.cancel()
            readFinishedSemaphore.wait()
            throw SystemProcessRunnerError.timedOut
        }

        process.waitUntilExit()
        let data = drainState.snapshotData()
        return ProcessResult(
            exitCode: process.terminationStatus,
            standardOutput: String(decoding: data, as: UTF8.self)
        )
    }

    private func terminateChildProcess(_ process: Process, exitSemaphore: DispatchSemaphore) {
        let pid = process.processIdentifier
        guard pid > 0 else {
            return
        }

        if exitSemaphore.wait(timeout: .now()) == .success {
            process.waitUntilExit()
            return
        }

        if process.isRunning {
            process.terminate()
        }
        if exitSemaphore.wait(timeout: .now() + terminationGracePeriod) == .success {
            process.waitUntilExit()
            return
        }

        if process.isRunning {
            _ = Darwin.kill(pid, SIGKILL)
            if exitSemaphore.wait(timeout: .now() + terminationGracePeriod) == .success {
                process.waitUntilExit()
            }
        }
    }
}

enum FinderExtensionManagerError: Error, Equatable, Sendable, LocalizedError {
    enum Step: Equatable, Sendable {
        case registerAppBundle
        case addExtension
        case enableExtension
    }

    case commandFailed(step: Step, exitCode: Int32)

    var errorDescription: String? {
        appLocalized(
            "finderExtension.error.registrationFailed",
            fallback: "Couldn't register the Finder extension."
        )
    }
}

final class FinderExtensionManager: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case enabled
        case disabled
        case notRegistered
        case unknown
    }

    static let lastRegisteredVersionKey = "lastRegisteredExtensionVersion"
    static let smokeSkipRegistrationEnvironmentKey = "KONTEXT_SMOKE_SKIP_REGISTRATION"
    static let pluginkitPath = "/usr/bin/pluginkit"
    static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let appExtensionRelativePath = "Contents/PlugIns/KontextFinderSync.appex"
    static let loginItemsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    )!

    private let runner: any ProcessRunning
    private let userDefaults: UserDefaults
    private let environment: [String: String]
    private let extensionBundleIdentifier: String
    private let appBundleURL: URL
    private let operationLock = NSLock()

    init(
        runner: any ProcessRunning = SystemProcessRunner(),
        userDefaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extensionBundleIdentifier: String = KontextConstants.extensionBundleIdentifier,
        appBundleURL: URL = Bundle.main.bundleURL
    ) {
        self.runner = runner
        self.userDefaults = userDefaults
        self.environment = environment
        self.extensionBundleIdentifier = extensionBundleIdentifier
        self.appBundleURL = appBundleURL
    }

    static func appExtensionURL(in appBundleURL: URL) -> URL {
        appBundleURL.appendingPathComponent(appExtensionRelativePath, isDirectory: true)
    }

    func currentStatus() -> Status {
        let result: ProcessResult
        do {
            result = try runner.run(
                executablePath: Self.pluginkitPath,
                arguments: ["-m", "-v", "-i", extensionBundleIdentifier]
            )
        } catch {
            return .unknown
        }
        guard result.exitCode == 0 else {
            return .unknown
        }
        return Self.parseStatus(
            from: result.standardOutput,
            extensionBundleIdentifier: extensionBundleIdentifier,
            expectedExtensionURL: Self.appExtensionURL(in: appBundleURL.standardizedFileURL)
        )
    }

    private struct ParsedRecord {
        let status: Status
        let path: String?
    }

    static func parseStatus(
        from output: String,
        extensionBundleIdentifier: String = KontextConstants.extensionBundleIdentifier,
        expectedExtensionURL: URL? = nil
    ) -> Status {
        let records = output
            .split(whereSeparator: \.isNewline)
            .compactMap { parseRecord(from: $0, extensionBundleIdentifier: extensionBundleIdentifier) }

        guard !records.isEmpty else {
            return .notRegistered
        }

        guard let expectedExtensionURL, records.contains(where: { $0.path != nil }) else {
            return records.count == 1 ? records[0].status : .unknown
        }

        guard records.allSatisfy({ $0.path != nil }) else {
            return .unknown
        }

        let expectedPath = canonicalPath(for: expectedExtensionURL)
        let matchingRecords = records.filter { $0.path == expectedPath }

        guard let firstMatch = matchingRecords.first else {
            return .notRegistered
        }

        if matchingRecords.allSatisfy({ $0.status == firstMatch.status }) {
            return firstMatch.status
        }
        return .unknown
    }

    private static func parseRecord(
        from rawLine: Substring,
        extensionBundleIdentifier: String
    ) -> ParsedRecord? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }

        let flagCharacter: Character?
        let afterFlag: Substring
        if let first = trimmed.first,
           let second = trimmed.dropFirst().first,
           second.isWhitespace {
            flagCharacter = first
            afterFlag = trimmed.dropFirst().drop(while: \.isWhitespace)
        } else {
            flagCharacter = nil
            afterFlag = trimmed[...]
        }

        guard afterFlag.hasPrefix(extensionBundleIdentifier) else {
            return nil
        }

        let afterIdentifier = afterFlag.dropFirst(extensionBundleIdentifier.count)
        let remainder: Substring
        if afterIdentifier.isEmpty {
            remainder = afterIdentifier
        } else if afterIdentifier.first == "(" {
            guard let closeParen = afterIdentifier.firstIndex(of: ")") else {
                return nil
            }
            let afterParen = afterIdentifier[afterIdentifier.index(after: closeParen)...]
            guard afterParen.isEmpty || afterParen.first?.isWhitespace == true else {
                return nil
            }
            remainder = afterParen
        } else if afterIdentifier.first?.isWhitespace == true {
            remainder = afterIdentifier
        } else {
            return nil
        }

        let status: Status
        switch flagCharacter {
        case "+":
            status = .enabled
        case "-":
            status = .disabled
        default:
            status = .unknown
        }

        let path = extractExtensionPath(from: remainder).map { canonicalPath(for: $0) }
        return ParsedRecord(status: status, path: path)
    }

    private static func extractExtensionPath(from remainder: Substring) -> String? {
        if remainder.contains("\t") {
            let fields = remainder
                .split(separator: "\t", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if let last = fields.last, last.hasPrefix("/") {
                return last
            }
            return nil
        }

        let trimmed = remainder.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("/") {
            return trimmed
        }
        if let range = trimmed.range(of: " /") {
            return String(trimmed[trimmed.index(after: range.lowerBound)...])
        }
        return nil
    }

    private static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func canonicalPath(for path: String) -> String {
        canonicalPath(for: URL(fileURLWithPath: path))
    }

    func registerAndEnable(appBundleURL: URL) throws {
        try operationLock.withLock {
            try performRegisterAndEnable(appBundleURL: appBundleURL)
        }
    }

    private func performRegisterAndEnable(appBundleURL: URL) throws {
        let bundleURL = appBundleURL.standardizedFileURL
        let appexURL = Self.appExtensionURL(in: bundleURL)

        try runChecked(
            step: .registerAppBundle,
            executablePath: Self.lsregisterPath,
            arguments: ["-f", bundleURL.path]
        )
        try runChecked(
            step: .addExtension,
            executablePath: Self.pluginkitPath,
            arguments: ["-a", appexURL.path]
        )
        try runChecked(
            step: .enableExtension,
            executablePath: Self.pluginkitPath,
            arguments: ["-e", "use", "-i", extensionBundleIdentifier]
        )
    }

    static func registrationMarker(version: String, appBundleURL: URL) -> String {
        "\(version)|\(appBundleURL.standardizedFileURL.path)"
    }

    static func shouldPersistRegistrationMarker(for appBundleURL: URL) -> Bool {
        let path = appBundleURL.standardizedFileURL.path
        return !path.hasPrefix("/Volumes/") && !path.contains("/AppTranslocation/")
    }

    @discardableResult
    func ensureRegisteredIfNeeded(
        currentVersion: String,
        appBundleURL: URL
    ) throws -> Bool {
        if environment[Self.smokeSkipRegistrationEnvironmentKey] == "1" {
            return false
        }
        return try operationLock.withLock {
            let bundleURL = appBundleURL.standardizedFileURL
            let marker = Self.registrationMarker(version: currentVersion, appBundleURL: bundleURL)
            if userDefaults.string(forKey: Self.lastRegisteredVersionKey) == marker {
                return false
            }

            userDefaults.removeObject(forKey: Self.lastRegisteredVersionKey)
            try performRegisterAndEnable(appBundleURL: bundleURL)
            if Self.shouldPersistRegistrationMarker(for: bundleURL) {
                userDefaults.set(marker, forKey: Self.lastRegisteredVersionKey)
            }
            return true
        }
    }

    func recordSuccessfulRegistration(currentVersion: String, appBundleURL: URL) {
        let bundleURL = appBundleURL.standardizedFileURL
        guard Self.shouldPersistRegistrationMarker(for: bundleURL) else {
            return
        }
        let marker = Self.registrationMarker(version: currentVersion, appBundleURL: bundleURL)
        operationLock.withLock {
            userDefaults.set(marker, forKey: Self.lastRegisteredVersionKey)
        }
    }

    func openExtensionSettings() {
        _ = NSWorkspace.shared.open(Self.loginItemsSettingsURL)
    }

    private func runChecked(
        step: FinderExtensionManagerError.Step,
        executablePath: String,
        arguments: [String]
    ) throws {
        let result = try runner.run(executablePath: executablePath, arguments: arguments)
        guard result.exitCode == 0 else {
            throw FinderExtensionManagerError.commandFailed(
                step: step,
                exitCode: result.exitCode
            )
        }
    }
}
