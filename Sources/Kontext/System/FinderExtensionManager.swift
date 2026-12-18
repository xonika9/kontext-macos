import AppKit
import Darwin
import Foundation
import KontextCore

struct ProcessResult: Equatable, Sendable {
    let exitCode: Int32
    let standardOutput: String
    let standardError: String

    init(exitCode: Int32, standardOutput: String = "", standardError: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

protocol ProcessRunning: Sendable {
    func run(executablePath: String, arguments: [String]) throws -> ProcessResult
}

enum SystemProcessRunnerError: Error, Equatable, Sendable, LocalizedError {
    case timedOut

    var errorDescription: String? {
        appLocalized(
            "finderExtension.error.registrationFailed",
            fallback: "Couldn't register the Finder extension."
        )
    }
}

private final class PipeDrainState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func append(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else {
            return
        }
        lock.lock()
        buffer.append(bytes.bindMemory(to: UInt8.self))
        lock.unlock()
    }

    func snapshotData() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

struct SystemProcessRunner: ProcessRunning {
    static let defaultTimeout: TimeInterval = 15
    static let defaultTerminationGracePeriod: TimeInterval = 0.25

    let timeout: TimeInterval
    let terminationGracePeriod: TimeInterval

    init(
        timeout: TimeInterval = SystemProcessRunner.defaultTimeout,
        terminationGracePeriod: TimeInterval = SystemProcessRunner.defaultTerminationGracePeriod
    ) {
        self.timeout = max(0.01, timeout)
        self.terminationGracePeriod = max(0.01, terminationGracePeriod)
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
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? writeHandle.close()
            try? readHandle.close()
            throw error
        }

        // Close the parent's write end immediately so EOF arrives as soon as the child closes stdout.
        try? writeHandle.close()

        let readFD = readHandle.fileDescriptor
        let currentFlags = Darwin.fcntl(readFD, F_GETFL)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let drainState = PipeDrainState()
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
                    chunk.withUnsafeBytes { rawBuffer in
                        drainState.append(UnsafeRawBufferPointer(rebasing: rawBuffer.prefix(bytesRead)))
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
        if exitSemaphore.wait(timeout: deadline) == .timedOut {
            terminateChildProcess(process, exitSemaphore: exitSemaphore)
            drainState.markCancelled()
            readSource.cancel()
            readFinishedSemaphore.wait()
            throw SystemProcessRunnerError.timedOut
        }

        if readFinishedSemaphore.wait(timeout: deadline) == .timedOut {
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

        // Terminate only the exact child process spawned by this invocation.
        process.terminate()
        if exitSemaphore.wait(timeout: .now() + terminationGracePeriod) == .success {
            return
        }

        if process.isRunning {
            _ = Darwin.kill(pid, SIGKILL)
            _ = exitSemaphore.wait(timeout: .now() + terminationGracePeriod)
        }
    }
}

enum FinderExtensionManagerError: Error, Equatable, Sendable, LocalizedError {
    case commandFailed(executablePath: String, arguments: [String], exitCode: Int32)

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

    init(
        runner: any ProcessRunning = SystemProcessRunner(),
        userDefaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extensionBundleIdentifier: String = KontextConstants.extensionBundleIdentifier
    ) {
        self.runner = runner
        self.userDefaults = userDefaults
        self.environment = environment
        self.extensionBundleIdentifier = extensionBundleIdentifier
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
            extensionBundleIdentifier: extensionBundleIdentifier
        )
    }

    static func parseStatus(
        from output: String,
        extensionBundleIdentifier: String = KontextConstants.extensionBundleIdentifier
    ) -> Status {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains(extensionBundleIdentifier) else {
                continue
            }
            if line.hasPrefix("+") {
                return .enabled
            }
            if line.hasPrefix("-") {
                return .disabled
            }
            return .unknown
        }
        return .notRegistered
    }

    func registerAndEnable(appBundleURL: URL) throws {
        let bundleURL = appBundleURL.standardizedFileURL
        let appexURL = bundleURL.appendingPathComponent(
            Self.appExtensionRelativePath,
            isDirectory: true
        )

        try runChecked(
            executablePath: Self.lsregisterPath,
            arguments: ["-f", bundleURL.path]
        )
        try runChecked(
            executablePath: Self.pluginkitPath,
            arguments: ["-a", appexURL.path]
        )
        try runChecked(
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
        let bundleURL = appBundleURL.standardizedFileURL
        let marker = Self.registrationMarker(version: currentVersion, appBundleURL: bundleURL)
        if userDefaults.string(forKey: Self.lastRegisteredVersionKey) == marker {
            return false
        }

        // Clear any stale marker before re-registering so a temporary copy (DMG or
        // App Translocation) invalidates an earlier permanent installation's marker.
        userDefaults.removeObject(forKey: Self.lastRegisteredVersionKey)
        try registerAndEnable(appBundleURL: bundleURL)
        if Self.shouldPersistRegistrationMarker(for: bundleURL) {
            userDefaults.set(marker, forKey: Self.lastRegisteredVersionKey)
        }
        return true
    }

    func openExtensionSettings() {
        _ = NSWorkspace.shared.open(Self.loginItemsSettingsURL)
    }

    private func runChecked(executablePath: String, arguments: [String]) throws {
        let result = try runner.run(executablePath: executablePath, arguments: arguments)
        guard result.exitCode == 0 else {
            throw FinderExtensionManagerError.commandFailed(
                executablePath: executablePath,
                arguments: arguments,
                exitCode: result.exitCode
            )
        }
    }
}
