import Foundation
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class IncomingURLTests: XCTestCase {
    // MARK: - EarlyURLInterceptor end-to-end

    func testEarlyURLInterceptorBufferedAndLiveCommandsExecuteExactlyOnce() async throws {
        let harness = try makeHarness()
        let token = try harness.tokenStore.ensureToken()

        let bufferedURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: token
            )
        )
        harness.earlyURLInterceptor.receive(bufferedURL)
        XCTAssertTrue(harness.earlyURLInterceptor.hasBufferedURLs)
        XCTAssertTrue(try harness.destinationFileNames().isEmpty)

        harness.delegate.attachIncomingURLHandlers()
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertFalse(harness.earlyURLInterceptor.hasBufferedURLs)
        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 1)

        let liveCreateURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "txt",
                token: token
            )
        )
        harness.earlyURLInterceptor.receive(liveCreateURL)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md", "Untitled.txt"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 2)

        let createdFile = harness.destinationDirectory.appendingPathComponent("Untitled.md")
        let openURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .openInVSCode,
                targets: [createdFile],
                token: token
            )
        )
        harness.earlyURLInterceptor.receive(openURL)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(harness.launcher.calls.count, 1)
        XCTAssertEqual(harness.launcher.calls.first?.targetURLs, [createdFile.standardizedFileURL])
    }

    // MARK: - ForwardedURLQueue + SingleInstanceGate end-to-end

    func testForwardedURLPipelineBufferedLiveAndRepeatedDrainExecuteExactlyOnce() async throws {
        let harness = try makeHarness()
        let token = try harness.tokenStore.ensureToken()

        // Pre-seed a URL in the real temp ForwardedURLQueue before the primary claims the session.
        let preSeededURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: token
            )
        )
        let directQueue = ForwardedURLQueue(directoryURL: harness.pendingURLsDirectory)
        try directQueue.enqueue(preSeededURL)

        XCTAssertEqual(harness.primaryGate.claimSession(), .primary)
        XCTAssertEqual(harness.secondaryGate.claimSession(), .secondary)

        // Secondary forwards a second URL before AppDelegate attaches its handlers.
        let earlyForwardedURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "txt",
                token: token
            )
        )
        harness.secondaryGate.forwardURLToPrimary(earlyForwardedURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)

        // Neither command should have executed before attachIncomingURLHandlers().
        XCTAssertTrue(try harness.destinationFileNames().isEmpty)

        harness.delegate.attachIncomingURLHandlers()
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md", "Untitled.txt"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 2)
        XCTAssertTrue(try harness.pendingQueueFileNames().isEmpty)

        // Repeated drain signals must not double-execute already-drained commands.
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md", "Untitled.txt"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 2)

        // Live forwarded command after attachment executes once; another drain signal is a no-op.
        let liveForwardedURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: token
            )
        )
        harness.secondaryGate.forwardURLToPrimary(liveForwardedURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(
            try harness.destinationFileNames(),
            ["Untitled 2.md", "Untitled.md", "Untitled.txt"]
        )
        XCTAssertEqual(harness.revealer.revealedBatches.count, 3)
        XCTAssertTrue(try harness.pendingQueueFileNames().isEmpty)
    }

    // MARK: - Authorization boundary end-to-end

    func testUnauthorizedCommandsCreateNoFilesAndSubsequentValidCommandSucceeds() async throws {
        let harness = try makeHarness()
        let initialToken = try harness.tokenStore.ensureToken()

        XCTAssertEqual(harness.primaryGate.claimSession(), .primary)
        XCTAssertEqual(harness.secondaryGate.claimSession(), .secondary)
        harness.delegate.attachIncomingURLHandlers()

        // 1. Foreign scheme with otherwise valid parameters and token.
        var foreignComponents = try XCTUnwrap(
            URLComponents(
                url: try ActionURLCodec.encode(
                    KontextCommand(
                        action: .createFile,
                        targets: [harness.destinationDirectory],
                        templateID: "md",
                        token: initialToken
                    )
                ),
                resolvingAgainstBaseURL: false
            )
        )
        foreignComponents.scheme = "https"
        let foreignSchemeURL = try XCTUnwrap(foreignComponents.url)
        harness.earlyURLInterceptor.receive(foreignSchemeURL)
        harness.secondaryGate.forwardURLToPrimary(foreignSchemeURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(foreignSchemeURL))

        // 2. Wrong token (valid 64-hex format, different value).
        let wrongToken = initialToken.hasPrefix("0")
            ? "1" + initialToken.dropFirst()
            : "0" + initialToken.dropFirst()
        let wrongTokenURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: wrongToken
            )
        )
        harness.earlyURLInterceptor.receive(wrongTokenURL)
        harness.secondaryGate.forwardURLToPrimary(wrongTokenURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(wrongTokenURL))

        // 3. Missing token query parameter.
        var missingTokenComponents = URLComponents()
        missingTokenComponents.scheme = KontextConstants.urlScheme
        missingTokenComponents.host = KontextConstants.urlHost
        missingTokenComponents.queryItems = [
            URLQueryItem(name: "action", value: ActionID.createFile.rawValue),
            URLQueryItem(name: "template", value: "md"),
            URLQueryItem(name: "target", value: harness.destinationDirectory.path)
        ]
        let missingTokenURL = try XCTUnwrap(missingTokenComponents.url)
        harness.earlyURLInterceptor.receive(missingTokenURL)
        harness.secondaryGate.forwardURLToPrimary(missingTokenURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(missingTokenURL))

        // 4. Stale / rotated token: command signed with the previous token after rotation.
        let staleTokenURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: initialToken
            )
        )
        try FileManager.default.removeItem(at: harness.tokenStore.fileURL)
        let rotatedToken = try harness.tokenStore.ensureToken()
        XCTAssertNotEqual(rotatedToken, initialToken)

        harness.earlyURLInterceptor.receive(staleTokenURL)
        harness.secondaryGate.forwardURLToPrimary(staleTokenURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(staleTokenURL))

        // 5. Overly permissive (0644) ipc.token rejected even when URL carries the exact rotated token.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: harness.tokenStore.fileURL.path
        )
        let validRotatedURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [harness.destinationDirectory],
                templateID: "md",
                token: rotatedToken
            )
        )
        harness.earlyURLInterceptor.receive(validRotatedURL)
        harness.secondaryGate.forwardURLToPrimary(validRotatedURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(validRotatedURL))

        await harness.delegate.waitForIncomingURLCommands()
        XCTAssertTrue(
            try harness.destinationFileNames().isEmpty,
            "No unauthorized or improperly secured command may create files"
        )
        XCTAssertTrue(harness.revealer.revealedBatches.isEmpty)
        XCTAssertTrue(harness.launcher.calls.isEmpty)

        // 6. Restoring 0600 permissions allows a subsequent valid command to succeed.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: harness.tokenStore.fileURL.path
        )
        harness.secondaryGate.forwardURLToPrimary(validRotatedURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 1)
    }

    // MARK: - Harness

    private func makeHarness() throws -> IncomingURLHarness {
        let root = try makeTempDirectory(prefix: "kontext-incoming-url")
        let supportDirectory = root.appendingPathComponent("Support", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("Destination", isDirectory: true)
        let templatesDirectory = supportDirectory.appendingPathComponent("Templates", isDirectory: true)
        let pendingURLsDirectory = supportDirectory.appendingPathComponent("pending-urls", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let suiteName = "dev.gotacat.Kontext.incoming-url-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let tokenStore = IPCTokenStore(
            fileURL: supportDirectory.appendingPathComponent("ipc.token")
        )
        let configStore = KontextConfigStore(
            fileURL: supportDirectory.appendingPathComponent("config.json")
        )
        let vsCodeLocator = FakeVSCodeLocator(
            url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
        )
        let launcher = IncomingRecordingAppLauncher()
        let revealer = IncomingRecordingFileRevealer()
        let executor = ActionExecutor(
            vsCodeLocator: vsCodeLocator,
            launcher: launcher,
            fileRevealer: revealer,
            templatesDirectoryURL: templatesDirectory
        )

        let notificationCenter = IncomingNotificationCenterSpy()
        let lockURL = supportDirectory.appendingPathComponent("test.instance.lock")
        let activationName = Notification.Name("dev.gotacat.Kontext.tests.activate.\(UUID().uuidString)")
        let primaryChannel = DistributedActivationChannel(
            name: activationName,
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: notificationCenter,
            pendingURLsDirectory: pendingURLsDirectory
        )
        let secondaryChannel = DistributedActivationChannel(
            name: activationName,
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: notificationCenter,
            pendingURLsDirectory: pendingURLsDirectory
        )
        let primaryGate = SingleInstanceGate(
            lock: InstanceLock(url: lockURL),
            channel: primaryChannel,
            sleep: { _ in }
        )
        let secondaryGate = SingleInstanceGate(
            lock: InstanceLock(url: lockURL),
            channel: secondaryChannel,
            sleep: { _ in }
        )
        let earlyURLInterceptor = EarlyURLInterceptor()

        let delegate = AppDelegate(
            tokenStore: tokenStore,
            configStore: configStore,
            extensionManager: FinderExtensionManager(
                runner: IncomingNoopProcessRunner(),
                userDefaults: defaults,
                environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
            ),
            loginItem: LoginItemController(service: IncomingStubLoginItemService()),
            updates: UpdateViewModel(),
            executor: executor,
            earlyURLInterceptor: earlyURLInterceptor,
            singleInstanceGate: primaryGate,
            vsCodeLocator: vsCodeLocator,
            notifications: IncomingNoopNotificationPoster(),
            workspaceOpener: IncomingNoopWorkspaceOpener(),
            templatesDirectoryURL: templatesDirectory
        )

        return IncomingURLHarness(
            destinationDirectory: destinationDirectory,
            pendingURLsDirectory: pendingURLsDirectory,
            tokenStore: tokenStore,
            earlyURLInterceptor: earlyURLInterceptor,
            notificationCenter: notificationCenter,
            primaryGate: primaryGate,
            secondaryGate: secondaryGate,
            launcher: launcher,
            revealer: revealer,
            delegate: delegate
        )
    }
}

@MainActor
private struct IncomingURLHarness {
    let destinationDirectory: URL
    let pendingURLsDirectory: URL
    let tokenStore: IPCTokenStore
    let earlyURLInterceptor: EarlyURLInterceptor
    let notificationCenter: IncomingNotificationCenterSpy
    let primaryGate: SingleInstanceGate
    let secondaryGate: SingleInstanceGate
    let launcher: IncomingRecordingAppLauncher
    let revealer: IncomingRecordingFileRevealer
    let delegate: AppDelegate

    func destinationFileNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path).sorted()
    }

    func pendingQueueFileNames() throws -> [String] {
        guard FileManager.default.fileExists(atPath: pendingURLsDirectory.path) else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(atPath: pendingURLsDirectory.path).sorted()
    }
}

private struct IncomingLaunchCall: Equatable, Sendable {
    let bundleIdentifier: String
    let applicationURL: URL
    let targetURLs: [URL]
}

private final class IncomingRecordingAppLauncher: ExternalAppLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedCalls: [IncomingLaunchCall] = []

    var calls: [IncomingLaunchCall] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws {
        lock.withLock {
            recordedCalls.append(
                IncomingLaunchCall(
                    bundleIdentifier: bundleIdentifier,
                    applicationURL: applicationURL,
                    targetURLs: targetURLs
                )
            )
        }
    }
}

private final class IncomingRecordingFileRevealer: FileRevealing, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedBatches: [[URL]] = []

    var revealedBatches: [[URL]] {
        lock.lock()
        defer { lock.unlock() }
        return recordedBatches
    }

    func reveal(_ urls: [URL]) {
        lock.lock()
        recordedBatches.append(urls)
        lock.unlock()
    }
}

private final class IncomingNotificationCenterSpy: InstanceNotificationCenter, @unchecked Sendable {
    private final class ObservationToken: NSObject {}

    private struct ObserverEntry {
        let name: Notification.Name?
        let handler: @Sendable (Notification) -> Void
    }

    private let lock = NSLock()
    private var observers: [ObjectIdentifier: ObserverEntry] = [:]

    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        let token = ObservationToken()
        lock.lock()
        observers[ObjectIdentifier(token)] = ObserverEntry(name: name, handler: block)
        lock.unlock()
        return token
    }

    func removeObserver(_ observer: Any) {
        guard let token = observer as? ObservationToken else {
            return
        }
        lock.lock()
        observers.removeValue(forKey: ObjectIdentifier(token))
        lock.unlock()
    }

    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    ) {}

    func deliver(_ name: Notification.Name) {
        lock.lock()
        let handlers = observers.values
            .filter { $0.name == nil || $0.name == name }
            .map(\.handler)
        lock.unlock()

        let notification = Notification(name: name, object: nil, userInfo: nil)
        for handler in handlers {
            handler(notification)
        }
    }
}

private struct IncomingNoopProcessRunner: ProcessRunning {
    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        ProcessResult(exitCode: 0)
    }
}

@MainActor
private final class IncomingStubLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

private struct IncomingNoopNotificationPoster: NotificationPosting {
    func postConfigChanged() {}
}

private final class IncomingNoopWorkspaceOpener: WorkspaceOpening {
    @discardableResult
    func open(_ url: URL) -> Bool { true }
}
