import AppKit
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class AppDelegateTerminationTests: XCTestCase {
    func testTerminationProceedsImmediatelyWithoutRunningCommands() throws {
        let delegate = try makeIsolatedAppDelegate(
            replyToTermination: { _ in XCTFail("Immediate termination needs no deferred reply") }
        )

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
    }

    func testTerminationWaitsForTemplateCopyToFinish() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let replied = expectation(description: "Termination reply")
        var replies: [Bool] = []
        let delegate = try makeDelegate(for: copy, gracePeriod: 30) {
            replies.append($0)
            replied.fulfill()
        }

        XCTAssertNotNil(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: copy.createdFileURL.path),
            "An in-flight copy must not expose a partial visible file"
        )
        XCTAssertEqual(replies, [])

        copy.resume()
        await fulfillment(of: [replied], timeout: 5)

        XCTAssertEqual(replies, [true])
        XCTAssertEqual(try Data(contentsOf: copy.createdFileURL), copy.contents)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
    }

    func testTerminationProceedsAfterGracePeriodWhenCommandIsStuck() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let replied = expectation(description: "Termination reply")
        var replies: [Bool] = []
        let delegate = try makeDelegate(for: copy, gracePeriod: 0.05) {
            replies.append($0)
            replied.fulfill()
        }

        XCTAssertNotNil(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        await fulfillment(of: [replied], timeout: 5)
        XCTAssertEqual(replies, [true])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: copy.createdFileURL.path),
            "The reply must come from the grace period without publishing a partial file"
        )

        copy.resume()
        await delegate.waitForIncomingURLCommands()
        await Task.yield()
        XCTAssertEqual(replies, [true], "A late completion must not reply twice")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: copy.createdFileURL.path),
            "A cancelled copy must clean up its temporary file instead of publishing"
        )
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: copy.destinationURL.path).isEmpty
        )
    }

    func testIncomingURLIsRejectedWhileDeferredTerminationIsPending() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let secondDestination = copy.root.appendingPathComponent("SecondDestination", isDirectory: true)
        try FileManager.default.createDirectory(at: secondDestination, withIntermediateDirectories: true)

        let tokenReadCount = LockedTestState(0)
        let replied = expectation(description: "Termination reply")
        let token = copy.token
        let delegate = try makeIsolatedAppDelegate(
            root: copy.root,
            executor: copy.makeExecutor(),
            tokenReader: {
                tokenReadCount.withLock { $0 += 1 }
                return token
            },
            terminationGracePeriod: 30,
            replyToTermination: { _ in replied.fulfill() }
        )

        XCTAssertNotNil(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)
        XCTAssertEqual(tokenReadCount.value, 1)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)

        let secondURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [secondDestination],
                templateID: "txt",
                token: token
            )
        )
        XCTAssertNil(delegate.handleIncomingURL(secondURL))
        XCTAssertEqual(tokenReadCount.value, 1, "Rejected URL during termination must not perform work")

        copy.resume()
        await fulfillment(of: [replied], timeout: 5)

        XCTAssertEqual(try Data(contentsOf: copy.createdFileURL), copy.contents)
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: secondDestination.path).isEmpty,
            "Rejected URL during deferred termination must not create files"
        )
    }

    func testIncomingURLIsRejectedAfterImmediateTerminationAndWillTerminate() throws {
        let token = String(repeating: "a1b2c3d4", count: 8)
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let commandURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destination],
                templateID: "txt",
                token: token
            )
        )

        let afterShouldTerminateReads = LockedTestState(0)
        let shouldTerminateDelegate = try makeIsolatedAppDelegate(
            root: root,
            tokenReader: {
                afterShouldTerminateReads.withLock { $0 += 1 }
                return token
            }
        )
        XCTAssertEqual(shouldTerminateDelegate.applicationShouldTerminate(.shared), .terminateNow)
        XCTAssertNil(shouldTerminateDelegate.handleIncomingURL(commandURL))
        XCTAssertEqual(afterShouldTerminateReads.value, 0)

        let afterWillTerminateReads = LockedTestState(0)
        let willTerminateDelegate = try makeIsolatedAppDelegate(
            root: root,
            tokenReader: {
                afterWillTerminateReads.withLock { $0 += 1 }
                return token
            }
        )
        willTerminateDelegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
        XCTAssertNil(willTerminateDelegate.handleIncomingURL(commandURL))
        XCTAssertEqual(afterWillTerminateReads.value, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    func testWillTerminateInvalidatesGraceTimerCancelsTasksAndDisconnectsObservers() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let secondDestination = copy.root.appendingPathComponent("SecondDestination", isDirectory: true)
        let pendingURLsDirectory = copy.root.appendingPathComponent("pending-urls", isDirectory: true)
        try FileManager.default.createDirectory(at: secondDestination, withIntermediateDirectories: true)

        let notificationCenter = NotificationCenterSpy()
        let lockURL = copy.root.appendingPathComponent("test.instance.lock")
        let activationName = Notification.Name("dev.gotacat.Kontext.tests.terminate.\(UUID().uuidString)")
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
        XCTAssertEqual(primaryGate.claimSession(), .primary)
        XCTAssertEqual(secondaryGate.claimSession(), .secondary)

        let earlyURLInterceptor = EarlyURLInterceptor()
        var replies: [Bool] = []
        let token = copy.token
        let delegate = try makeIsolatedAppDelegate(
            root: copy.root,
            executor: copy.makeExecutor(),
            earlyURLInterceptor: earlyURLInterceptor,
            singleInstanceGate: primaryGate,
            tokenReader: { token },
            terminationGracePeriod: 0.05,
            replyToTermination: { replies.append($0) }
        )

        delegate.attachIncomingURLHandlers()
        XCTAssertNotNil(primaryGate.onActivationRequest)
        XCTAssertNotNil(primaryGate.onForwardedURL)
        XCTAssertTrue(earlyURLInterceptor.hasObserver)

        let runningTask = try XCTUnwrap(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertFalse(runningTask.isCancelled)

        delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )

        XCTAssertTrue(runningTask.isCancelled, "applicationWillTerminate must cancel remaining incoming command tasks")
        await delegate.waitForIncomingURLCommands()
        XCTAssertNil(primaryGate.onActivationRequest)
        XCTAssertNil(primaryGate.onForwardedURL)
        XCTAssertFalse(earlyURLInterceptor.hasObserver)

        let lateURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [secondDestination],
                templateID: "txt",
                token: token
            )
        )
        earlyURLInterceptor.receive(lateURL)
        XCTAssertTrue(
            earlyURLInterceptor.hasBufferedURLs,
            "Detached EarlyURLInterceptor must not deliver to the terminated delegate"
        )
        secondaryGate.forwardURLToPrimary(lateURL)
        notificationCenter.deliver(KontextConstants.forwardedURLNotification)
        notificationCenter.deliver(activationName)

        // Wait well past the 0.05s grace period to confirm the timer was invalidated.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(replies, [], "Invalidated grace timer must not reply after applicationWillTerminate")

        copy.resume()
        await runningTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.createdFileURL.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: copy.destinationURL.path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: secondDestination.path).isEmpty)
    }

    private func makeDelegate(
        for copy: PausedTemplateCopy,
        gracePeriod: TimeInterval,
        reply: @escaping @MainActor (Bool) -> Void
    ) throws -> AppDelegate {
        let token = copy.token
        return try makeIsolatedAppDelegate(
            root: copy.root,
            executor: copy.makeExecutor(),
            tokenReader: { token },
            terminationGracePeriod: gracePeriod,
            replyToTermination: reply
        )
    }
}

/// Copies a multi-chunk custom template and blocks before writing the second chunk.
@MainActor
private final class PausedTemplateCopy {
    let root: URL
    let token = String(repeating: "a1b2c3d4", count: 8)
    let contents = Data(repeating: 0x61, count: 3 * 64 * 1024)
    let paused = XCTestExpectation(description: "Copy paused before the second chunk")

    private let gate = DispatchSemaphore(value: 0)
    private let templatesURL: URL
    let destinationURL: URL

    var createdFileURL: URL {
        destinationURL.appendingPathComponent("Large.txt")
    }

    init(root: URL) throws {
        self.root = root
        templatesURL = root.appendingPathComponent("Templates", isDirectory: true)
        destinationURL = root.appendingPathComponent("Destination", isDirectory: true)
        for directory in [templatesURL, destinationURL] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try contents.write(to: templatesURL.appendingPathComponent("Large.txt"))
    }

    func makeExecutor() -> ActionExecutor {
        let writeCount = LockedTestState(0)
        let paused = self.paused
        let gate = self.gate
        return ActionExecutor(
            vsCodeLocator: FakeVSCodeLocator(url: nil),
            launcher: FakeAppLauncher(),
            fileRevealer: FakeFileRevealer(),
            templatesDirectoryURL: templatesURL,
            writeChunk: { descriptor, buffer, count in
                let call = writeCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if call == 2 {
                    paused.fulfill()
                    // Bounded so a failed assertion cannot hang the test run.
                    _ = gate.wait(timeout: .now() + 10)
                }
                return Darwin.write(descriptor, buffer, count)
            }
        )
    }

    func commandURL() throws -> URL {
        try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destinationURL],
                templateID: "custom:Large.txt",
                token: token
            )
        )
    }

    func resume() {
        gate.signal()
    }
}
