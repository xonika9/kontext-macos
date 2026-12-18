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
        let initialStat = try lstatItem(at: lockURL)
        XCTAssertEqual(initialStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(initialStat.st_mode & 0o7777, 0o600)

        XCTAssertFalse(try second.acquire())
        XCTAssertTrue(first.isHeld)
        XCTAssertFalse(second.isHeld)

        let contendedStat = try lstatItem(at: lockURL)
        XCTAssertEqual(contendedStat.st_ino, initialStat.st_ino)

        first.release()
        XCTAssertTrue(try second.acquire())
        let reacquiredStat = try lstatItem(at: lockURL)
        XCTAssertEqual(reacquiredStat.st_ino, initialStat.st_ino)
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

        crashed = nil

        XCTAssertTrue(try follower.acquire())
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
        follower.release()
    }

    func testAcquireCreatesSupportDirectoryWith0700WithoutModifyingParentPermissions() throws {
        let parent = directory.appendingPathComponent("Parent", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)

        let supportDir = parent.appendingPathComponent("Kontext", isDirectory: true)
        let nestedLockURL = supportDir.appendingPathComponent("instance.lock", isDirectory: false)
        let lock = InstanceLock(url: nestedLockURL)

        let previousMask = umask(0o000)
        defer { umask(previousMask) }

        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }

        let parentMode = (try FileManager.default.attributesOfItem(atPath: parent.path)[.posixPermissions] as? NSNumber)?.uint16Value
        let supportMode = (try FileManager.default.attributesOfItem(atPath: supportDir.path)[.posixPermissions] as? NSNumber)?.uint16Value
        let lockMode = (try FileManager.default.attributesOfItem(atPath: nestedLockURL.path)[.posixPermissions] as? NSNumber)?.uint16Value

        XCTAssertEqual(parentMode, 0o755, "Parent directory permissions must not be modified")
        XCTAssertEqual(supportMode, 0o700, "Freshly created support directory must be 0700")
        XCTAssertEqual(lockMode, 0o600, "Lock file must be 0600")
    }

    func testSymlinkSupportDirectoryIsRejectedWithoutTouchingTarget() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let victimDir = directory.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victimDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimDir.path)

        let symlinkDir = directory.appendingPathComponent("Kontext", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: victimDir)

        let lock = InstanceLock(url: symlinkDir.appendingPathComponent("instance.lock"))
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)

        let victimMode = (try FileManager.default.attributesOfItem(atPath: victimDir.path)[.posixPermissions] as? NSNumber)?.uint16Value
        XCTAssertEqual(victimMode, 0o755, "Symlink target directory permissions must not be changed")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: victimDir.path).isEmpty)
    }

    func testFIFOLockPathIsRejectedPromptlyWithoutChangingPermissions() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        XCTAssertEqual(mkfifo(lockURL.path, 0o644), 0)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)

        let lock = InstanceLock(url: lockURL) { _, _ in
            XCTFail("flock must not be called on a FIFO")
            return 0
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)

        let fifoStat = try lstatItem(at: lockURL)
        XCTAssertEqual(fifoStat.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(fifoStat.st_mode & 0o7777, 0o644)
    }

    func testDirectoryLockPathIsRejectedWithoutChangingPermissions() throws {
        try FileManager.default.createDirectory(
            at: lockURL,
            withIntermediateDirectories: true
        )
        XCTAssertEqual(chmod(lockURL.path, 0o755), 0)

        let lock = InstanceLock(url: lockURL) { _, _ in
            XCTFail("flock must not be called on a directory")
            return 0
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)

        let dirStat = try lstatItem(at: lockURL)
        XCTAssertEqual(dirStat.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(dirStat.st_mode & 0o7777, 0o755)
    }

    func testSymlinkToExistingFileIsRejectedWithoutModifyingTargetPermissions() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let target = directory.appendingPathComponent("target")
        try Data("keep".utf8).write(to: target)
        XCTAssertEqual(chmod(target.path, 0o644), 0)
        try FileManager.default.createSymbolicLink(
            at: lockURL,
            withDestinationURL: target
        )

        let lock = InstanceLock(url: lockURL) { _, _ in
            XCTFail("flock must not be called on a symlink")
            return 0
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)

        let targetStat = try lstatItem(at: target)
        XCTAssertEqual(targetStat.st_mode & 0o7777, 0o644)
    }

    func testForeignOwnedRegularLockFileIsRejectedWithoutChangingPermissions() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try Data().write(to: lockURL)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)

        let lock = InstanceLock(
            url: lockURL,
            expectedOwnerUID: getuid() &+ 1
        ) { _, _ in
            XCTFail("flock must not be called on a file owned by another user")
            return 0
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)

        let fileStat = try lstatItem(at: lockURL)
        XCTAssertEqual(fileStat.st_mode & 0o7777, 0o644)
    }

    func testOwnedRegularLockFileTightensPermissionsTo0600WithoutChangingInode() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try Data().write(to: lockURL)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)
        let beforeStat = try lstatItem(at: lockURL)

        let lock = InstanceLock(url: lockURL)
        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }

        let afterStat = try lstatItem(at: lockURL)
        XCTAssertEqual(afterStat.st_ino, beforeStat.st_ino)
        XCTAssertEqual(afterStat.st_mode & 0o7777, 0o600)
    }

    func testFlockRetriesCleanlyOnEINTR() throws {
        let attempts = AttemptCounter()
        let lock = InstanceLock(url: lockURL) { descriptor, operation in
            let current = attempts.increment()
            if current <= 2 {
                errno = EINTR
                return -1
            }
            return flock(descriptor, operation)
        }

        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }
        XCTAssertTrue(lock.isHeld)
        XCTAssertEqual(attempts.count, 3)
    }

    private func lstatItem(at url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return info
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

    func testSecondCopyAsksTheRunningOneToComeForwardAndGivesUp() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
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

    func testSecondaryForwardsPendingURLToThePrimary() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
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

        channel.deliverForwardedURL(url)
        XCTAssertEqual(receivedURLs, [url])
    }

    func testOversizedURLIsNotForwardedOrBufferedBySingleInstanceGate() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let channel = ActivationChannelSpy()
        let primary = makeGate(channel: channel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondary = makeGate(channel: channel, lockURL: lockURL)
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let exactURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes)
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)

        secondary.forwardURLToPrimary(oversizedURL)
        XCTAssertTrue(channel.postedURLs.isEmpty)

        secondary.forwardURLToPrimary(exactURL)
        XCTAssertEqual(channel.postedURLs, [exactURL])

        channel.deliverForwardedURL(oversizedURL)
        channel.deliverForwardedURL(exactURL)

        var receivedURLs: [URL] = []
        primary.onForwardedURL = { receivedURLs.append($0) }
        XCTAssertEqual(receivedURLs, [exactURL])
    }

    func testLockFailureDoesNotNotifyOrFallBack() throws {
        let directory = try makeTempDirectory(prefix: "kontext-gate")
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

    func testInvalidLockObjectsReturnFailedWithoutPostingSignals() throws {
        let directory = try makeTempDirectory(prefix: "kontext-gate-invalid")

        // FIFO
        let fifoURL = directory.appendingPathComponent("fifo.lock")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o644), 0)
        XCTAssertEqual(chmod(fifoURL.path, 0o644), 0)

        // Directory
        let dirURL = directory.appendingPathComponent("dir.lock")
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(dirURL.path, 0o755), 0)

        // Symlink to existing file
        let targetURL = directory.appendingPathComponent("target.txt")
        try Data("keep".utf8).write(to: targetURL)
        XCTAssertEqual(chmod(targetURL.path, 0o644), 0)
        let symlinkURL = directory.appendingPathComponent("symlink.lock")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

        for lockURL in [fifoURL, dirURL, symlinkURL] {
            let channel = ActivationChannelSpy()
            let gate = SingleInstanceGate(
                lock: InstanceLock(url: lockURL),
                channel: channel,
                sleep: { _ in }
            )

            XCTAssertEqual(gate.claimSession(), .failed)
            XCTAssertEqual(channel.postedRequests, 0)
            XCTAssertEqual(channel.postedURLs, [])
            XCTAssertFalse(channel.isObserving)
        }

        var fifoStat = stat()
        XCTAssertEqual(lstat(fifoURL.path, &fifoStat), 0)
        XCTAssertEqual(fifoStat.st_mode & 0o7777, 0o644)

        var dirStat = stat()
        XCTAssertEqual(lstat(dirURL.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o7777, 0o755)

        var targetStat = stat()
        XCTAssertEqual(lstat(targetURL.path, &targetStat), 0)
        XCTAssertEqual(targetStat.st_mode & 0o7777, 0o644)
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
        let url = lockURL ?? makeGateTempDirectory().appendingPathComponent("instance.lock")
        return SingleInstanceGate(
            lock: InstanceLock(url: url),
            channel: channel,
            sleep: sleep
        )
    }

    private func makeGateTempDirectory() -> URL {
        (try? makeTempDirectory(prefix: "kontext-gate"))
            ?? FileManager.default.temporaryDirectory
    }
}

final class DistributedActivationChannelTests: XCTestCase {
    func testForwardedURLUsesPrivateQueueFileAndPayloadFreeNotification() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let primaryChannel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )
        let recorder = URLRecorder()
        primaryChannel.observeForwardedURLs { url in
            recorder.append(url)
        }
        XCTAssertTrue(spy.postedNotifications.isEmpty)
        XCTAssertTrue(recorder.urls.isEmpty)

        let secondaryChannel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )
        let url = URL(
            string: "kontext://run?action=createFile&token=secret-token&target=%2Ftmp&template=md"
        )!
        secondaryChannel.postForwardedURL(url)

        XCTAssertEqual(spy.postedNotifications.count, 1)
        let posted = try XCTUnwrap(spy.postedNotifications.first)
        XCTAssertEqual(posted.name, KontextConstants.forwardedURLNotification)
        XCTAssertNil(posted.object)
        XCTAssertNil(posted.userInfo, "Forwarded URL notifications must not carry the URL or IPC token")
        XCTAssertTrue(posted.deliverImmediately)
        XCTAssertTrue(recorder.urls.isEmpty, "Delivery happens only after the notification arrives")

        let entries = try FileManager.default.contentsOfDirectory(
            at: pendingDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(entries.count, 1)
        let pendingFile = try XCTUnwrap(entries.first)
        XCTAssertEqual(pendingFile.pathExtension, "url")
        XCTAssertNotNil(UUID(uuidString: pendingFile.deletingPathExtension().lastPathComponent))
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: pendingFile.path)
        XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o600)
        XCTAssertEqual(try String(contentsOf: pendingFile, encoding: .utf8), url.absoluteString)

        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: pendingDirectory.path)
        XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o700)

        spy.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertEqual(recorder.urls, [url])
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty,
            "Pending URL files must be removed after delivery"
        )
    }

    func testPreExistingPendingURLsAreDrainedOnStartupWithoutNotification() throws {
        let pendingDirectory = makePendingDirectory()
        let queue = ForwardedURLQueue(directoryURL: pendingDirectory)
        let url = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp")!
        try queue.enqueue(url)

        let spy = NotificationCenterSpy()
        let channel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )
        let recorder = URLRecorder()
        channel.observeForwardedURLs { url in
            recorder.append(url)
        }

        XCTAssertEqual(recorder.urls, [url])
        XCTAssertTrue(spy.postedNotifications.isEmpty)
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty
        )
    }

    func testStalePendingURLsAreDiscardedAndRemovedWithoutExecution() throws {
        let pendingDirectory = makePendingDirectory()
        let queue = ForwardedURLQueue(directoryURL: pendingDirectory)
        let staleURL = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        try queue.enqueue(staleURL)

        let entries = try FileManager.default.contentsOfDirectory(
            at: pendingDirectory,
            includingPropertiesForKeys: nil
        )
        let staleFile = try XCTUnwrap(entries.first)
        let expiredDate = Date().addingTimeInterval(-(ForwardedURLQueue.defaultMaxAge + 30))
        try FileManager.default.setAttributes(
            [.modificationDate: expiredDate, .creationDate: expiredDate],
            ofItemAtPath: staleFile.path
        )

        let drained = queue.drain()
        XCTAssertTrue(drained.isEmpty, "Stale queued URLs must not execute after expiration")
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty,
            "Stale queued URL files must still be removed"
        )
    }

    func testDrainIgnoresSymlinkedQueueDirectoryWithoutTouchingTarget() throws {
        let root = try makeTempDirectory()
        let victimDirectory = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victimDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: victimDirectory.path)
        let victimFile = victimDirectory.appendingPathComponent("\(UUID().uuidString).url")
        try Data("kontext://run?action=createFile&token=abc&target=%2Ftmp".utf8).write(to: victimFile)

        let symlinkQueue = root.appendingPathComponent("pending-urls", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkQueue, withDestinationURL: victimDirectory)

        let queue = ForwardedURLQueue(directoryURL: symlinkQueue)
        XCTAssertTrue(queue.drain().isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: victimFile.path),
            "drain() must never follow a symlinked pending-urls directory or delete files behind it"
        )
    }

    func testDrainPreservesForeignURLDirectoriesAndNonUUIDFiles() throws {
        let pendingDirectory = makePendingDirectory()
        let queue = ForwardedURLQueue(directoryURL: pendingDirectory)
        let validURL = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        try queue.enqueue(validURL)

        let foreignDirectory = pendingDirectory.appendingPathComponent("keep.url", isDirectory: true)
        try FileManager.default.createDirectory(at: foreignDirectory, withIntermediateDirectories: true)
        let nestedFile = foreignDirectory.appendingPathComponent("important.txt")
        try Data("keep".utf8).write(to: nestedFile)

        let uuidDirectory = pendingDirectory.appendingPathComponent("\(UUID().uuidString).url", isDirectory: true)
        try FileManager.default.createDirectory(at: uuidDirectory, withIntermediateDirectories: true)

        let nonUUIDFile = pendingDirectory.appendingPathComponent("notes.url")
        try Data("kontext://run?action=createFile&token=abc&target=%2Ftmp".utf8).write(to: nonUUIDFile)

        let drained = queue.drain()
        XCTAssertEqual(drained, [validURL])
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: uuidDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nonUUIDFile.path))
    }

    func testEnqueuePinsDirectoryDescriptorAcrossPathSwap() throws {
        let root = try makeTempDirectory(prefix: "kontext-pin")
        let queuePath = root.appendingPathComponent("pending-urls", isDirectory: true)
        let relocatedOriginal = root.appendingPathComponent("pending-urls-original", isDirectory: true)
        let replacementDirectory = root.appendingPathComponent("replacement", isDirectory: true)

        try FileManager.default.createDirectory(at: queuePath, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queuePath.path)
        try FileManager.default.createDirectory(at: replacementDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: replacementDirectory.path)

        let swapError = LockedErrorBox()
        let queue = ForwardedURLQueue(
            directoryURL: queuePath,
            onDirectoryOpened: {
                do {
                    try FileManager.default.moveItem(at: queuePath, to: relocatedOriginal)
                    try FileManager.default.moveItem(at: replacementDirectory, to: queuePath)
                } catch {
                    swapError.store(error)
                }
            }
        )

        let url = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        try queue.enqueue(url)
        XCTAssertNil(swapError.error)

        let swappedAttributes = try FileManager.default.attributesOfItem(atPath: queuePath.path)
        XCTAssertEqual(
            (swappedAttributes[.posixPermissions] as? NSNumber)?.uint16Value,
            0o755,
            "Swapped directory at queue path must not be chmodded"
        )
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: queuePath.path).isEmpty,
            "Swapped directory at queue path must not receive any files"
        )

        let originalAttributes = try FileManager.default.attributesOfItem(atPath: relocatedOriginal.path)
        XCTAssertEqual(
            (originalAttributes[.posixPermissions] as? NSNumber)?.uint16Value,
            0o700,
            "Pinned original directory must be chmodded to 0700"
        )
        let originalEntries = try FileManager.default.contentsOfDirectory(
            at: relocatedOriginal,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(originalEntries.count, 1)
        let publishedFile = try XCTUnwrap(originalEntries.first)
        XCTAssertEqual(publishedFile.pathExtension, "url")
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: publishedFile.path)
        XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o600)
        XCTAssertEqual(try String(contentsOf: publishedFile, encoding: .utf8), url.absoluteString)

        let originalQueue = ForwardedURLQueue(directoryURL: relocatedOriginal)
        XCTAssertEqual(originalQueue.drain(), [url])
    }

    func testEnqueueRejectsSymlinkedQueueDirectoryWithoutModifyingTarget() throws {
        let root = try makeTempDirectory(prefix: "kontext-symlink-enqueue")
        let victimDirectory = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victimDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimDirectory.path)

        let symlinkQueue = root.appendingPathComponent("pending-urls", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkQueue, withDestinationURL: victimDirectory)

        let url = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        let queue = ForwardedURLQueue(directoryURL: symlinkQueue)
        XCTAssertThrowsError(try queue.enqueue(url)) { error in
            guard case ForwardedURLQueue.QueueError.unavailableQueueDirectory = error else {
                XCTFail("Expected unavailableQueueDirectory, got \(error)")
                return
            }
        }

        let victimAttributes = try FileManager.default.attributesOfItem(atPath: victimDirectory.path)
        XCTAssertEqual(
            (victimAttributes[.posixPermissions] as? NSNumber)?.uint16Value,
            0o755,
            "enqueue() must never chmod a symlink target directory"
        )
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: victimDirectory.path).isEmpty,
            "enqueue() must never write files into a symlink target directory"
        )

        let danglingTarget = root.appendingPathComponent("dangling-target", isDirectory: true)
        let danglingSymlink = root.appendingPathComponent("dangling-pending-urls", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: danglingSymlink, withDestinationURL: danglingTarget)

        let danglingQueue = ForwardedURLQueue(directoryURL: danglingSymlink)
        XCTAssertThrowsError(try danglingQueue.enqueue(url)) { error in
            guard case ForwardedURLQueue.QueueError.unavailableQueueDirectory = error else {
                XCTFail("Expected unavailableQueueDirectory, got \(error)")
                return
            }
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: danglingTarget.path),
            "enqueue() must never create a dangling symlink target"
        )
    }

    func testConcurrentWritersAndSingleDrainerDeliverEveryWriteOnceWithoutTempFiles() throws {
        let pendingDirectory = makePendingDirectory()
        let writerCount = 6
        let urlsPerWriter = 25

        let enqueuedRecorder = URLRecorder()
        let drainedRecorder = URLRecorder()
        let writeErrors = LockedErrorBox()
        let writersDone = LockedFlag()

        let writersGroup = DispatchGroup()
        let drainerGroup = DispatchGroup()

        drainerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let drainer = ForwardedURLQueue(directoryURL: pendingDirectory)
            while !writersDone.value {
                for url in drainer.drain() {
                    drainedRecorder.append(url)
                }
            }
            for url in drainer.drain() {
                drainedRecorder.append(url)
            }
            drainerGroup.leave()
        }

        for writerIndex in 0..<writerCount {
            writersGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let writer = ForwardedURLQueue(directoryURL: pendingDirectory)
                for itemIndex in 0..<urlsPerWriter {
                    let url = URL(
                        string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fw\(writerIndex)-i\(itemIndex)"
                    )!
                    do {
                        try writer.enqueue(url)
                        enqueuedRecorder.append(url)
                    } catch {
                        writeErrors.store(error)
                    }
                }
                writersGroup.leave()
            }
        }

        writersGroup.wait()
        writersDone.setTrue()
        drainerGroup.wait()

        XCTAssertNil(writeErrors.error)
        let enqueued = enqueuedRecorder.urls
        let drained = drainedRecorder.urls
        XCTAssertEqual(enqueued.count, writerCount * urlsPerWriter)
        XCTAssertEqual(drained.count, enqueued.count, "Every successful write must be delivered exactly once")
        XCTAssertEqual(Set(drained), Set(enqueued))

        let remainingEntries = try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path)
        XCTAssertTrue(
            remainingEntries.isEmpty,
            "No .tmp or .url files should remain after final drain, found: \(remainingEntries)"
        )
    }

    func testDrainEnforcesStrict0600PermissionsAndCleansOnlyStaleMatchingTempFiles() throws {
        let pendingDirectory = makePendingDirectory()
        let externalRoot = try makeTempDirectory(prefix: "kontext-symlink-target")
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let queue = ForwardedURLQueue(
            directoryURL: pendingDirectory,
            now: { fixedNow }
        )

        try FileManager.default.createDirectory(
            at: pendingDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: pendingDirectory.path
        )

        let staleTempDate = fixedNow.addingTimeInterval(
            -(ForwardedURLQueue.defaultTempFileGracePeriod + 10)
        )
        let freshTempDate = fixedNow.addingTimeInterval(-5)

        // 1. Two fresh queued commands: 0600 (accepted) and 0644 (rejected & unlinked).
        let privateURL = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fprivate")!
        let privateFile = pendingDirectory.appendingPathComponent("\(UUID().uuidString).url")
        try Data(privateURL.absoluteString.utf8).write(to: privateFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: fixedNow],
            ofItemAtPath: privateFile.path
        )

        let overlyBroadURL = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp%2Fpublic")!
        let overlyBroadFile = pendingDirectory.appendingPathComponent("\(UUID().uuidString).url")
        try Data(overlyBroadURL.absoluteString.utf8).write(to: overlyBroadFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644, .modificationDate: fixedNow],
            ofItemAtPath: overlyBroadFile.path
        )

        // 2. One old and one fresh .UUID.tmp file (neither should ever be executed).
        let staleTempFile = pendingDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data("kontext://run?action=createFile&token=abc&target=%2Ftmp%2Fstale-tmp".utf8)
            .write(to: staleTempFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: staleTempDate],
            ofItemAtPath: staleTempFile.path
        )

        let freshTempFile = pendingDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data("kontext://run?action=createFile&token=abc&target=%2Ftmp%2Ffresh-tmp".utf8)
            .write(to: freshTempFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: freshTempDate],
            ofItemAtPath: freshTempFile.path
        )

        // 3. Symlinks matching both .UUID.tmp and UUID.url pointing to external targets.
        let tempSymlinkTarget = externalRoot.appendingPathComponent("temp-target.txt")
        try Data("keep-temp-target".utf8).write(to: tempSymlinkTarget)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: staleTempDate],
            ofItemAtPath: tempSymlinkTarget.path
        )
        let tempSymlink = pendingDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try FileManager.default.createSymbolicLink(
            at: tempSymlink,
            withDestinationURL: tempSymlinkTarget
        )

        let urlSymlinkTarget = externalRoot.appendingPathComponent("url-target.txt")
        try Data("kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fsymlink".utf8)
            .write(to: urlSymlinkTarget)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: fixedNow],
            ofItemAtPath: urlSymlinkTarget.path
        )
        let urlSymlink = pendingDirectory.appendingPathComponent("\(UUID().uuidString).url")
        try FileManager.default.createSymbolicLink(
            at: urlSymlink,
            withDestinationURL: urlSymlinkTarget
        )

        // 4. A subdirectory (matching .UUID.tmp name) with a nested file and old mtime.
        let tempSubdirectory = pendingDirectory.appendingPathComponent(
            ".\(UUID().uuidString).tmp",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: tempSubdirectory, withIntermediateDirectories: true)
        let nestedFile = tempSubdirectory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: nestedFile)
        try FileManager.default.setAttributes(
            [.modificationDate: staleTempDate],
            ofItemAtPath: tempSubdirectory.path
        )

        // 5. Unrelated filenames with old mtime.
        let unrelatedTempFile = pendingDirectory.appendingPathComponent(".not-a-uuid.tmp")
        try Data("unrelated".utf8).write(to: unrelatedTempFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: staleTempDate],
            ofItemAtPath: unrelatedTempFile.path
        )

        let drained = queue.drain()

        // Only the 0600 queued command is delivered.
        XCTAssertEqual(drained, [privateURL])

        // Processed 0600, rejected 0644, and stale .UUID.tmp are removed.
        XCTAssertFalse(FileManager.default.fileExists(atPath: privateFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: overlyBroadFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTempFile.path))

        // Fresh .UUID.tmp, symlinks and their targets, subdirectory, and unrelated file remain intact.
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshTempFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempSymlinkTarget.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: urlSymlinkTarget.path))
        var linkStat = stat()
        XCTAssertEqual(lstat(tempSymlink.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(lstat(urlSymlink.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedTempFile.path))
    }

    func testForwardedURLAtExact256KiBEnqueuesNotifiesAndDrains() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let primaryChannel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )
        let recorder = URLRecorder()
        primaryChannel.observeForwardedURLs { url in
            recorder.append(url)
        }

        let secondaryChannel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )
        let exactURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes)
        secondaryChannel.postForwardedURL(exactURL)

        XCTAssertEqual(spy.postedNotifications.count, 1)
        spy.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertEqual(recorder.urls, [exactURL])
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty
        )
    }

    func testOversizedForwardedURLIsRejectedBeforeQueueingOrPostingNotification() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let secondaryChannel = DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: spy,
            pendingURLsDirectory: pendingDirectory
        )

        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)
        secondaryChannel.postForwardedURL(oversizedURL)

        XCTAssertTrue(spy.postedNotifications.isEmpty)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: pendingDirectory.path),
            "Oversized URLs must be rejected before creating pending-urls/ or writing queue files"
        )

        let queue = ForwardedURLQueue(directoryURL: pendingDirectory)
        XCTAssertThrowsError(try queue.enqueue(oversizedURL)) { error in
            XCTAssertEqual(error as? ForwardedURLQueue.QueueError, .urlTooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingDirectory.path))
    }

    private func makePendingDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kontext-pending-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("pending-urls", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }
        return directory
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class URLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        recorded.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private final class LockedErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?

    func store(_ error: Error) {
        lock.lock()
        if stored == nil {
            stored = error
        }
        lock.unlock()
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setTrue() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

private final class NotificationCenterSpy: InstanceNotificationCenter, @unchecked Sendable {
    struct PostedNotification {
        let name: Notification.Name
        let object: String?
        let userInfo: [AnyHashable: Any]?
        let deliverImmediately: Bool
    }

    private final class ObservationToken: NSObject {}

    private struct ObserverEntry {
        let name: Notification.Name?
        let handler: @Sendable (Notification) -> Void
    }

    private let lock = NSLock()
    private var observers: [ObjectIdentifier: ObserverEntry] = [:]
    private var posted: [PostedNotification] = []

    var postedNotifications: [PostedNotification] {
        lock.lock()
        defer { lock.unlock() }
        return posted
    }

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
    ) {
        lock.lock()
        posted.append(
            PostedNotification(
                name: name,
                object: object,
                userInfo: userInfo,
                deliverImmediately: deliverImmediately
            )
        )
        lock.unlock()
    }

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
