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

        let bufferedURL = try harness.createFileURL(templateID: "md", token: token)
        harness.earlyURLInterceptor.receive(bufferedURL)
        XCTAssertTrue(harness.earlyURLInterceptor.hasBufferedURLs)
        XCTAssertTrue(try harness.destinationFileNames().isEmpty)

        harness.delegate.attachIncomingURLHandlers()
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertFalse(harness.earlyURLInterceptor.hasBufferedURLs)
        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 1)

        let liveCreateURL = try harness.createFileURL(templateID: "txt", token: token)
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

        let preSeededURL = try harness.createFileURL(templateID: "md", token: token)
        let directQueue = ForwardedURLQueue(directoryURL: harness.pendingURLsDirectory)
        try directQueue.enqueue(preSeededURL)

        XCTAssertEqual(harness.primaryGate.claimSession(), .primary)
        XCTAssertEqual(harness.secondaryGate.claimSession(), .secondary)

        let earlyForwardedURL = try harness.createFileURL(templateID: "txt", token: token)
        harness.secondaryGate.forwardURLToPrimary(earlyForwardedURL)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)

        XCTAssertTrue(try harness.destinationFileNames().isEmpty)

        harness.delegate.attachIncomingURLHandlers()
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md", "Untitled.txt"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 2)
        XCTAssertTrue(try harness.pendingQueueFileNames().isEmpty)

        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md", "Untitled.txt"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 2)

        let liveForwardedURL = try harness.createFileURL(templateID: "md", token: token)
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

    func testColdStartMissedForwardedURLNotificationDrainsWhenHandlersAttach() async throws {
        let harness = try makeHarness()
        let token = try harness.tokenStore.ensureToken()

        XCTAssertEqual(harness.primaryGate.claimSession(), .primary)
        XCTAssertEqual(harness.secondaryGate.claimSession(), .secondary)

        let missedURL = try harness.createFileURL(templateID: "md", token: token)
        harness.secondaryGate.forwardURLToPrimary(missedURL)
        // Simulate distnoted not yet delivering the distributed notification during cold start.
        XCTAssertEqual(try harness.pendingQueueFileNames().count, 1)
        XCTAssertTrue(try harness.destinationFileNames().isEmpty)

        harness.delegate.attachIncomingURLHandlers()
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 1)
        XCTAssertTrue(
            try harness.pendingQueueFileNames().isEmpty,
            "Pending URL file must be drained and deleted when handlers attach"
        )

        // A delayed notification arriving after attachment must not execute the command again.
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        await harness.delegate.waitForIncomingURLCommands()

        XCTAssertEqual(try harness.destinationFileNames(), ["Untitled.md"])
        XCTAssertEqual(harness.revealer.revealedBatches.count, 1)
    }

    // MARK: - Authorization boundary end-to-end

    func testUnauthorizedCommandsCreateNoFilesAndSubsequentValidCommandSucceeds() async throws {
        let harness = try makeHarness()
        let initialToken = try harness.tokenStore.ensureToken()

        XCTAssertEqual(harness.primaryGate.claimSession(), .primary)
        XCTAssertEqual(harness.secondaryGate.claimSession(), .secondary)
        harness.delegate.attachIncomingURLHandlers()

        var foreignComponents = try XCTUnwrap(
            URLComponents(
                url: try harness.createFileURL(templateID: "md", token: initialToken),
                resolvingAgainstBaseURL: false
            )
        )
        foreignComponents.scheme = "https"
        let foreignSchemeURL = try XCTUnwrap(foreignComponents.url)
        assertRejectedOnAllRoutes(foreignSchemeURL, in: harness)

        let wrongToken = initialToken.hasPrefix("0")
            ? "1" + initialToken.dropFirst()
            : "0" + initialToken.dropFirst()
        let wrongTokenURL = try harness.createFileURL(templateID: "md", token: wrongToken)
        assertRejectedOnAllRoutes(wrongTokenURL, in: harness)

        var missingTokenComponents = URLComponents()
        missingTokenComponents.scheme = KontextConstants.urlScheme
        missingTokenComponents.host = KontextConstants.urlHost
        missingTokenComponents.queryItems = [
            URLQueryItem(name: "action", value: ActionID.createFile.rawValue),
            URLQueryItem(name: "template", value: "md"),
            URLQueryItem(name: "target", value: harness.destinationDirectory.path)
        ]
        let missingTokenURL = try XCTUnwrap(missingTokenComponents.url)
        assertRejectedOnAllRoutes(missingTokenURL, in: harness)

        let staleTokenURL = try harness.createFileURL(templateID: "md", token: initialToken)
        try FileManager.default.removeItem(at: harness.tokenStore.fileURL)
        let rotatedToken = try harness.tokenStore.ensureToken()
        XCTAssertNotEqual(rotatedToken, initialToken)

        assertRejectedOnAllRoutes(staleTokenURL, in: harness)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: harness.tokenStore.fileURL.path
        )
        let validRotatedURL = try harness.createFileURL(templateID: "md", token: rotatedToken)
        assertRejectedOnAllRoutes(validRotatedURL, in: harness)

        await harness.delegate.waitForIncomingURLCommands()
        XCTAssertTrue(
            try harness.destinationFileNames().isEmpty,
            "No unauthorized or improperly secured command may create files"
        )
        XCTAssertTrue(harness.revealer.revealedBatches.isEmpty)
        XCTAssertTrue(harness.launcher.calls.isEmpty)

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

    func testURLHandlerIsInstalledBeforeClaimingTheSession() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Sources/Kontext/main.swift"),
            encoding: .utf8
        )
        let install = try XCTUnwrap(source.range(of: "earlyURLInterceptor.install()"))
        let claim = try XCTUnwrap(source.range(of: "SingleInstanceGate.shared.claimSession()"))
        XCTAssertLessThan(
            install.lowerBound,
            claim.lowerBound,
            "Claiming first would drop a cold-start URL that arrives while the app is still setting up"
        )
    }

    // MARK: - Harness

    private func assertRejectedOnAllRoutes(
        _ url: URL,
        in harness: IncomingURLHarness,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        harness.earlyURLInterceptor.receive(url)
        harness.secondaryGate.forwardURLToPrimary(url)
        harness.notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertNil(harness.delegate.handleIncomingURL(url), file: file, line: line)
    }

    private func makeHarness() throws -> IncomingURLHarness {
        let root = try makeTempDirectory(prefix: "kontext-incoming-url")
        let supportDirectory = root.appendingPathComponent("Support", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("Destination", isDirectory: true)
        let templatesDirectory = supportDirectory.appendingPathComponent("Templates", isDirectory: true)
        let pendingURLsDirectory = supportDirectory.appendingPathComponent("pending-urls", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let tokenStore = IPCTokenStore(
            fileURL: supportDirectory.appendingPathComponent("ipc.token")
        )
        let vsCodeLocator = FakeVSCodeLocator(
            url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
        )
        let launcher = FakeAppLauncher()
        let revealer = FakeFileRevealer()
        let executor = ActionExecutor(
            vsCodeLocator: vsCodeLocator,
            launcher: launcher,
            fileRevealer: revealer,
            templatesDirectoryURL: templatesDirectory
        )

        let notificationCenter = NotificationCenterSpy()
        let lockURL = supportDirectory.appendingPathComponent("test.instance.lock")
        let activationName = Notification.Name("dev.gotacat.Kontext.tests.activate.\(UUID().uuidString)")
        let makeGate = {
            SingleInstanceGate(
                lock: InstanceLock(url: lockURL),
                channel: DistributedActivationChannel(
                    name: activationName,
                    forwardedURLName: KontextConstants.forwardedURLNotification,
                    center: notificationCenter,
                    pendingURLsDirectory: pendingURLsDirectory
                ),
                sleep: { _ in }
            )
        }
        let primaryGate = makeGate()
        let secondaryGate = makeGate()
        let earlyURLInterceptor = EarlyURLInterceptor()

        let delegate = try makeIsolatedAppDelegate(
            root: supportDirectory,
            tokenStore: tokenStore,
            executor: executor,
            earlyURLInterceptor: earlyURLInterceptor,
            singleInstanceGate: primaryGate,
            vsCodeLocator: vsCodeLocator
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
    let notificationCenter: NotificationCenterSpy
    let primaryGate: SingleInstanceGate
    let secondaryGate: SingleInstanceGate
    let launcher: FakeAppLauncher
    let revealer: FakeFileRevealer
    let delegate: AppDelegate

    func createFileURL(templateID: String, token: String) throws -> URL {
        try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destinationDirectory],
                templateID: templateID,
                token: token
            )
        )
    }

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
