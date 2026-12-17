import Darwin
import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

final class InstanceLockTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kontext-lock-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private var lockURL: URL {
        directory.appendingPathComponent("instance.lock")
    }

    func testSecondClaimIsRefusedWhileTheFirstIsHeld() throws {
        let first = InstanceLock(url: lockURL)
        let second = InstanceLock(url: lockURL)

        XCTAssertTrue(try first.acquire())
        XCTAssertFalse(try second.acquire())
        XCTAssertTrue(first.isHeld)
        XCTAssertFalse(second.isHeld)

        first.release()
        XCTAssertTrue(try second.acquire())
        second.release()
    }

    func testFlockFailureIsReportedAsAnErrorRatherThanContention() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let lock = InstanceLock(url: lockURL) { _, _ in
            errno = EIO
            return -1
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
    }

    func testSymlinkLockPathIsRejectedWithoutTouchingTarget() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let target = directory.appendingPathComponent("target")
        try FileManager.default.createSymbolicLink(
            at: lockURL,
            withDestinationURL: target
        )
        let lock = InstanceLock(url: lockURL)

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(
                error as? InstanceLock.Failure,
                .unavailableLockFile
            )
        }
        XCTAssertFalse(lock.isHeld)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testAbnormalTerminationLeavesNoStaleClaim() throws {
        var crashed: InstanceLock? = InstanceLock(url: lockURL)
        XCTAssertTrue(try XCTUnwrap(crashed).acquire())

        let follower = InstanceLock(url: lockURL)
        XCTAssertFalse(try follower.acquire())

        // Dropping the owner without releasing models a process that died
        // without cleaning up: the kernel drops the lock with the descriptor.
        crashed = nil

        XCTAssertTrue(try follower.acquire())
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
        follower.release()
    }
}

final class InstanceIdentityTests: XCTestCase {
    func testLockLocationFollowsTheBundleAndLivesUnderKontextSupport() {
        let first = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Kontext"
        )
        let second = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Kontext"
        )
        let other = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.SomethingElse"
        )

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(first.lastPathComponent, "dev.gotacat.Kontext.instance.lock")
        XCTAssertEqual(first.deletingLastPathComponent().lastPathComponent, "Kontext")
        XCTAssertTrue(first.path.contains("Application Support/Kontext/"))
        XCTAssertEqual(InstanceIdentity.fallbackBundleIdentifier, "dev.gotacat.Kontext")
    }

    func testActivationChannelIsScopedToTheBundleIdentifier() {
        XCTAssertEqual(
            InstanceIdentity.activationNotificationName(
                bundleIdentifier: "dev.gotacat.Kontext"
            ),
            Notification.Name("dev.gotacat.Kontext.activateRunningInstance")
        )
        XCTAssertEqual(
            KontextConstants.forwardedURLNotification,
            Notification.Name("dev.gotacat.Kontext.forwardedURL")
        )
    }
}

@MainActor
final class SingleInstanceGateTests: XCTestCase {
    func testFirstCopyBecomesPrimaryAndReceivesActivationAndForwardedURLs() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertEqual(channel.postedURLs, [])
        XCTAssertTrue(channel.isObserving)

        var activations = 0
        var receivedURLs: [URL] = []
        gate.onActivationRequest = { activations += 1 }
        gate.onForwardedURL = { receivedURLs.append($0) }

        channel.deliverActivationRequest()
        let url = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        channel.deliverForwardedURL(url)

        XCTAssertEqual(activations, 1)
        XCTAssertEqual(receivedURLs, [url])
    }

    func testEarlyForwardedURLsAreBufferedUntilHandlerAttaches() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)
        XCTAssertEqual(gate.claimSession(), .primary)

        let first = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fa")!
        let second = URL(string: "kontext://run?action=openInVSCode&token=abc&target=%2Ftmp%2Fb")!
        channel.deliverForwardedURL(first)
        channel.deliverForwardedURL(second)

        var receivedURLs: [URL] = []
        gate.onForwardedURL = { receivedURLs.append($0) }
        XCTAssertEqual(receivedURLs, [first, second])

        gate.onForwardedURL = { receivedURLs.append($0) }
        XCTAssertEqual(receivedURLs, [first, second], "Re-attaching must not replay buffered URLs")

        let third = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fc")!
        channel.deliverForwardedURL(third)
        XCTAssertEqual(receivedURLs, [first, second, third])
    }

    func testSecondCopyAsksTheRunningOneToComeForwardAndGivesUp() {
        let lockURL = makeTempDirectory().appendingPathComponent("instance.lock")
        let primaryChannel = ActivationChannelSpy()
        let primary = makeGate(channel: primaryChannel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = SleepRecorder()
        let secondary = makeGate(channel: secondaryChannel, lockURL: lockURL) { sleeps.record($0) }

        XCTAssertEqual(secondary.claimSession(), .secondary)
        XCTAssertEqual(
            secondaryChannel.postedRequests,
            SingleInstanceGate.activationAttempts
        )
        XCTAssertEqual(
            sleeps.durations,
            Array(
                repeating: SingleInstanceGate.activationRetryDelay,
                count: SingleInstanceGate.activationAttempts - 1
            )
        )
        XCTAssertFalse(
            secondaryChannel.isObserving,
            "A copy that is about to exit must not register observers"
        )
    }

    func testSecondaryForwardsPendingURLToThePrimary() {
        let lockURL = makeTempDirectory().appendingPathComponent("instance.lock")
        let channel = ActivationChannelSpy()
        let primary = makeGate(channel: channel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondary = makeGate(channel: channel, lockURL: lockURL)
        XCTAssertEqual(secondary.claimSession(), .secondary)

        var receivedURLs: [URL] = []
        primary.onForwardedURL = { receivedURLs.append($0) }

        let url = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp&template=md")!
        secondary.forwardURLToPrimary(url)

        XCTAssertEqual(channel.postedURLs, [url])
        XCTAssertTrue(receivedURLs.isEmpty)

        // Simulate the distributed notification bus delivering the forwarded URL.
        channel.deliverForwardedURL(url)
        XCTAssertEqual(receivedURLs, [url])
    }

    func testLockFailureDoesNotNotifyOrFallBack() throws {
        let directory = makeTempDirectory()
        let blocker = directory.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let channel = ActivationChannelSpy()
        let gate = SingleInstanceGate(
            lock: InstanceLock(
                url: blocker.appendingPathComponent("instance.lock")
            ),
            channel: channel,
            sleep: { _ in }
        )

        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertEqual(channel.postedURLs, [])
        XCTAssertFalse(channel.isObserving)
        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
    }

    func testEarlyActivationRequestsCoalesceIntoOneDelivery() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)
        XCTAssertEqual(gate.claimSession(), .primary)

        for _ in 0..<4 {
            channel.deliverActivationRequest()
        }

        var activations = 0
        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1)

        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1, "Re-attaching must not replay a delivery")

        channel.deliverActivationRequest()
        XCTAssertEqual(activations, 2)
    }

    func testClaimIsStableWhenAskedAgain() {
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel)

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(channel.activationObserverCount, 1)
        XCTAssertEqual(channel.forwardedURLObserverCount, 1)
    }

    private func makeGate(
        channel: ActivationChannelSpy,
        lockURL: URL? = nil,
        sleep: @escaping @Sendable (Duration) -> Void = { _ in }
    ) -> SingleInstanceGate {
        let url = lockURL ?? makeTempDirectory().appendingPathComponent("instance.lock")
        return SingleInstanceGate(
            lock: InstanceLock(url: url),
            channel: channel,
            sleep: sleep
        )
    }

    private func makeTempDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kontext-gate-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }
}

private final class SleepRecorder: @unchecked Sendable {
    private let mutex = NSLock()
    private var recorded: [Duration] = []

    func record(_ duration: Duration) {
        mutex.lock()
        recorded.append(duration)
        mutex.unlock()
    }

    var durations: [Duration] {
        mutex.lock()
        defer { mutex.unlock() }
        return recorded
    }
}

private final class ActivationChannelSpy: InstanceActivationChannel,
    @unchecked Sendable
{
    private let mutex = NSLock()
    private var activationHandlers: [() -> Void] = []
    private var urlHandlers: [(URL) -> Void] = []
    private var posted = 0
    private var postedURLValues: [URL] = []

    var isObserving: Bool {
        activationObserverCount > 0 && forwardedURLObserverCount > 0
    }

    var activationObserverCount: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return activationHandlers.count
    }

    var forwardedURLObserverCount: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return urlHandlers.count
    }

    var postedRequests: Int {
        mutex.lock()
        defer { mutex.unlock() }
        return posted
    }

    var postedURLs: [URL] {
        mutex.lock()
        defer { mutex.unlock() }
        return postedURLValues
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        mutex.lock()
        activationHandlers.append(handler)
        mutex.unlock()
    }

    func postActivationRequest() {
        mutex.lock()
        posted += 1
        mutex.unlock()
    }

    func observeForwardedURLs(_ handler: @escaping @Sendable (URL) -> Void) {
        mutex.lock()
        urlHandlers.append(handler)
        mutex.unlock()
    }

    func postForwardedURL(_ url: URL) {
        mutex.lock()
        postedURLValues.append(url)
        mutex.unlock()
    }

    func deliverActivationRequest() {
        mutex.lock()
        let current = activationHandlers
        mutex.unlock()
        current.forEach { $0() }
    }

    func deliverForwardedURL(_ url: URL) {
        mutex.lock()
        let current = urlHandlers
        mutex.unlock()
        current.forEach { $0(url) }
    }
}
