import AppKit
import Carbon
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

    func testSpecialFileAndSymlinkLockPathsAreRejectedWithoutTouchingTargets() throws {
        typealias Case = (name: String, setup: (URL) throws -> (lock: InstanceLock, verify: () throws -> Void))
        let cases: [Case] = [
            ("dangling symlink", { directory in
                let lockURL = directory.appendingPathComponent("instance.lock")
                let target = directory.appendingPathComponent("target")
                try FileManager.default.createSymbolicLink(at: lockURL, withDestinationURL: target)
                return (InstanceLock(url: lockURL), { XCTAssertFalse(FileManager.default.fileExists(atPath: target.path)) })
            }),
            ("FIFO", { directory in
                let lockURL = directory.appendingPathComponent("instance.lock")
                XCTAssertEqual(mkfifo(lockURL.path, 0o644), 0)
                XCTAssertEqual(chmod(lockURL.path, 0o644), 0)
                let lock = InstanceLock(url: lockURL) { _, _ in XCTFail("flock must not be called on a FIFO"); return 0 }
                return (lock, {
                    let fifoStat = try lstatItem(at: lockURL)
                    XCTAssertEqual(fifoStat.st_mode & S_IFMT, S_IFIFO)
                    XCTAssertEqual(fifoStat.st_mode & 0o7777, 0o644)
                })
            }),
            ("directory", { directory in
                let lockURL = directory.appendingPathComponent("instance.lock")
                try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)
                XCTAssertEqual(chmod(lockURL.path, 0o755), 0)
                let lock = InstanceLock(url: lockURL) { _, _ in XCTFail("flock must not be called on a directory"); return 0 }
                return (lock, {
                    let dirStat = try lstatItem(at: lockURL)
                    XCTAssertEqual(dirStat.st_mode & S_IFMT, S_IFDIR)
                    XCTAssertEqual(dirStat.st_mode & 0o7777, 0o755)
                })
            }),
            ("symlink to existing file", { directory in
                let lockURL = directory.appendingPathComponent("instance.lock")
                let target = directory.appendingPathComponent("target")
                try Data("keep".utf8).write(to: target)
                XCTAssertEqual(chmod(target.path, 0o644), 0)
                try FileManager.default.createSymbolicLink(at: lockURL, withDestinationURL: target)
                let lock = InstanceLock(url: lockURL) { _, _ in XCTFail("flock must not be called on a symlink"); return 0 }
                return (lock, {
                    let targetStat = try lstatItem(at: target)
                    XCTAssertEqual(targetStat.st_mode & 0o7777, 0o644)
                })
            })
        ]

        for (index, testCase) in cases.enumerated() {
            let caseDirectory = directory.appendingPathComponent("case-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: caseDirectory, withIntermediateDirectories: true)
            let (lock, verify) = try testCase.setup(caseDirectory)

            XCTAssertThrowsError(try lock.acquire(), testCase.name) { error in
                XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile, testCase.name)
            }
            XCTAssertFalse(lock.isHeld, testCase.name)
            try verify()
        }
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

        let parentMode = try posixPermissions(at: parent)
        let supportMode = try posixPermissions(at: supportDir)
        let lockMode = try posixPermissions(at: nestedLockURL)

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

        let victimMode = try posixPermissions(at: victimDir)
        XCTAssertEqual(victimMode, 0o755, "Symlink target directory permissions must not be changed")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: victimDir.path).isEmpty)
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
        let attempts = LockedTestState(0)
        let lock = InstanceLock(url: lockURL) { descriptor, operation in
            let current = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            if current <= 2 {
                errno = EINTR
                return -1
            }
            return flock(descriptor, operation)
        }

        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }
        XCTAssertTrue(lock.isHeld)
        XCTAssertEqual(attempts.value, 3)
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
                bundleIdentifier: "dev.gotacat.Kontext",
                environment: [:]
            ),
            Notification.Name("dev.gotacat.Kontext.activateRunningInstance")
        )
        XCTAssertEqual(
            InstanceIdentity.forwardedURLNotificationName(environment: [:]),
            KontextConstants.forwardedURLNotification
        )
        XCTAssertEqual(
            KontextConstants.forwardedURLNotification,
            Notification.Name("dev.gotacat.Kontext.forwardedURL")
        )
    }

    func testDataDirectoryOverrideValidationAndFallback() {
        let defaultSupport = KontextConstants.supportDirectoryURL()
        let invalidOverrides: [String?] = [
            nil, "", "relative/path", "./kontext-data", "/", "///", "/..", "/nonexistent/..",
            "/tmp/kontext\0evil", "/tmp/bad\0path"
        ]
        for invalid in invalidOverrides {
            XCTAssertNil(KontextConstants.validatedOverrideDirectoryURL(from: invalid), "\(String(describing: invalid))")
            let environment = invalid.map { [KontextConstants.dataDirectoryEnvironmentKey: $0] } ?? [:]
            XCTAssertEqual(
                KontextConstants.hostSupportDirectoryURL(environment: environment),
                defaultSupport,
                "\(String(describing: invalid))"
            )
        }
        XCTAssertEqual(KontextConstants.hostSupportDirectoryURL(environment: [:]), defaultSupport)

        let valid = KontextConstants.validatedOverrideDirectoryURL(from: "/tmp/kontext-isolated/nested/../data/")
        XCTAssertEqual(valid?.path, "/tmp/kontext-isolated/data")
        XCTAssertEqual(valid?.hasDirectoryPath, true)

        let overrideEnv = [KontextConstants.dataDirectoryEnvironmentKey: "/tmp/kontext-smoke-data"]
        let resolvedOverride = KontextConstants.hostSupportDirectoryURL(environment: overrideEnv)
        XCTAssertEqual(resolvedOverride.path, "/tmp/kontext-smoke-data")
        let pathCases: [(String, String)] = [
            (KontextConstants.configFileURL(in: resolvedOverride).path, "/tmp/kontext-smoke-data/config.json"),
            (KontextConstants.ipcTokenFileURL(in: resolvedOverride).path, "/tmp/kontext-smoke-data/ipc.token"),
            (KontextConstants.templatesDirectoryURL(in: resolvedOverride).path, "/tmp/kontext-smoke-data/Templates"),
            (KontextConstants.pendingURLsDirectoryURL(in: resolvedOverride).path, "/tmp/kontext-smoke-data/pending-urls")
        ]
        for (actual, expected) in pathCases {
            XCTAssertEqual(actual, expected)
        }
        XCTAssertEqual(
            KontextConstants.configFileURL().deletingLastPathComponent(),
            defaultSupport,
            "Default KontextConstants paths must remain anchored to the real user home for KontextFinderSync"
        )

        let overrideLock = InstanceIdentity.lockURL(bundleIdentifier: "dev.gotacat.Kontext", environment: overrideEnv)
        XCTAssertEqual(overrideLock.path, "/tmp/kontext-smoke-data/dev.gotacat.Kontext.instance.lock")
        let overrideActivation = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Kontext",
            environment: overrideEnv
        )
        let defaultActivation = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Kontext",
            environment: [:]
        )
        XCTAssertNotEqual(overrideActivation, defaultActivation)
        XCTAssertFalse(
            overrideActivation.rawValue.contains("kontext-smoke-data"),
            "Scoped distributed notification names must not leak filesystem paths"
        )
        let overrideForwarded = InstanceIdentity.forwardedURLNotificationName(environment: overrideEnv)
        XCTAssertNotEqual(overrideForwarded, KontextConstants.forwardedURLNotification)
        XCTAssertFalse(overrideForwarded.rawValue.contains("kontext-smoke-data"))
    }
}

@MainActor
final class SingleInstanceGateTests: XCTestCase {
    func testFirstCopyBecomesPrimaryAndReceivesActivationAndForwardedURLs() throws {
        let channel = ActivationChannelSpy()
        let gate = try makeGate(channel: channel)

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

    func testEarlyForwardedURLsAreBufferedUntilHandlerAttaches() throws {
        let channel = ActivationChannelSpy()
        let gate = try makeGate(channel: channel)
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

    func testSecondCopyClaimsWithoutActivatingAndRequestsActivationOnlyWhenAsked() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primaryChannel = ActivationChannelSpy()
        let primary = try makeGate(channel: primaryChannel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = LockedTestState<[Duration]>([])
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
            sleeps.withLock { $0.append(duration) }
        }

        XCTAssertEqual(secondary.claimSession(), .secondary)
        XCTAssertEqual(
            secondaryChannel.postedRequests,
            0,
            "claimSession() must not unconditionally activate Settings or sleep before checking for incoming URLs"
        )
        XCTAssertTrue(sleeps.value.isEmpty)
        XCTAssertFalse(
            secondaryChannel.isObserving,
            "A copy that is about to exit must not register observers"
        )

        secondary.requestActivationOfRunningInstance()
        XCTAssertGreaterThan(
            SingleInstanceGate.activationAttempts,
            1,
            "The winner may not have subscribed yet, so a single request could be missed"
        )
        XCTAssertEqual(
            secondaryChannel.postedRequests,
            SingleInstanceGate.activationAttempts
        )
        XCTAssertEqual(
            sleeps.value,
            Array(
                repeating: SingleInstanceGate.activationRetryDelay,
                count: SingleInstanceGate.activationAttempts - 1
            )
        )
    }

    func testSecondCopyForwardingURLDoesNotRequestActivationOrSleep() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primaryChannel = ActivationChannelSpy()
        let primary = try makeGate(channel: primaryChannel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = LockedTestState<[Duration]>([])
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
            sleeps.withLock { $0.append(duration) }
        }

        XCTAssertEqual(secondary.claimSession(), .secondary)
        let url = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp")!
        secondary.forwardURLToPrimary(url)

        XCTAssertEqual(secondaryChannel.postedURLs, [url])
        XCTAssertEqual(secondaryChannel.postedRequests, 0)
        XCTAssertTrue(sleeps.value.isEmpty)
    }

    func testRequestActivationIsNoOpUnlessSecondary() throws {
        let primaryChannel = ActivationChannelSpy()
        let primary = try makeGate(channel: primaryChannel)
        primary.requestActivationOfRunningInstance()
        XCTAssertEqual(primaryChannel.postedRequests, 0)

        XCTAssertEqual(primary.claimSession(), .primary)
        primary.requestActivationOfRunningInstance()
        XCTAssertEqual(primaryChannel.postedRequests, 0)

        let directory = try makeTempDirectory(prefix: "kontext-gate-failed")
        let blocker = directory.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let failedChannel = ActivationChannelSpy()
        let failed = try makeGate(channel: failedChannel, lockURL: blocker.appendingPathComponent("instance.lock"))
        XCTAssertEqual(failed.claimSession(), .failed)
        failed.requestActivationOfRunningInstance()
        XCTAssertEqual(failedChannel.postedRequests, 0)
    }

    func testMainActivatesRunningInstanceOnlyWhenNoBufferedURLArrived() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Sources/Kontext/main.swift"),
            encoding: .utf8
        )
        let handler = try XCTUnwrap(source.range(of: "SecondaryLaunchHandler.handleSecondaryLaunch("))
        let activate = try XCTUnwrap(source.range(of: "SingleInstanceGate.shared.requestActivationOfRunningInstance()"))
        let forward = try XCTUnwrap(source.range(of: "SingleInstanceGate.shared.forwardURLToPrimary(url)"))
        XCTAssertLessThan(handler.lowerBound, forward.lowerBound)
        XCTAssertLessThan(handler.lowerBound, activate.lowerBound)
        XCTAssertTrue(source.contains("interceptor: earlyURLInterceptor"))
    }

    func testSecondaryLaunchWithRejectedOversizedGetURLExitsImmediatelyWithoutActivating() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = LockedTestState<[Duration]>([])
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
            sleeps.withLock { $0.append(duration) }
        }
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let interceptor = EarlyURLInterceptor()
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = start
        var waitPolls = 0
        var drainPolls = 0

        SecondaryLaunchHandler.handleSecondaryLaunch(
            interceptor: interceptor,
            now: { currentTime },
            pumpNextEvent: { until in
                if until == .distantPast {
                    drainPolls += 1
                    return false
                }
                waitPolls += 1
                currentTime = until
                interceptor.handleGetURL(
                    self.makeGetURLEvent(urlString: oversizedURL.absoluteString),
                    withReplyEvent: NSAppleEventDescriptor.null()
                )
                return true
            },
            forwardURL: { secondary.forwardURLToPrimary($0) },
            activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
        )

        XCTAssertEqual(waitPolls, 1, "Secondary launch must stop waiting as soon as any kAEGetURL arrives")
        XCTAssertLessThan(
            currentTime.timeIntervalSince(start),
            SecondaryLaunchHandler.defaultWaitDuration,
            "Rejected kAEGetURL must not spin for the full 350ms wait window"
        )
        XCTAssertEqual(drainPolls, 1)
        XCTAssertTrue(interceptor.hasReceivedGetURLEvent)
        XCTAssertFalse(interceptor.hasBufferedURLs)
        XCTAssertTrue(secondaryChannel.postedURLs.isEmpty)
        XCTAssertEqual(
            secondaryChannel.postedRequests,
            0,
            "Rejected oversized kAEGetURL must not open the primary's Settings popover"
        )
        XCTAssertTrue(sleeps.value.isEmpty)
    }

    func testSecondaryLaunchWithRejectedNonKontextSchemeOrMissingDescriptorSuppressesActivation() throws {
        let rejectedEvents: [(String, NSAppleEventDescriptor)] = [
            ("non-kontext scheme", makeGetURLEvent(urlString: "https://example.com/open")),
            ("missing direct object", makeGetURLEvent(urlString: nil))
        ]

        for (label, event) in rejectedEvents {
            let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
            let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
            XCTAssertEqual(primary.claimSession(), .primary, label)

            let secondaryChannel = ActivationChannelSpy()
            let sleeps = LockedTestState<[Duration]>([])
            let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
                sleeps.withLock { $0.append(duration) }
            }
            XCTAssertEqual(secondary.claimSession(), .secondary, label)

            let interceptor = EarlyURLInterceptor()
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            var currentTime = start
            var waitPolls = 0

            SecondaryLaunchHandler.handleSecondaryLaunch(
                interceptor: interceptor,
                now: { currentTime },
                pumpNextEvent: { until in
                    guard until != .distantPast else {
                        return false
                    }
                    waitPolls += 1
                    currentTime = until
                    interceptor.handleGetURL(event, withReplyEvent: NSAppleEventDescriptor.null())
                    return true
                },
                forwardURL: { secondary.forwardURLToPrimary($0) },
                activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
            )

            XCTAssertEqual(waitPolls, 1, label)
            XCTAssertLessThan(
                currentTime.timeIntervalSince(start),
                SecondaryLaunchHandler.defaultWaitDuration,
                label
            )
            XCTAssertTrue(interceptor.hasReceivedGetURLEvent, label)
            XCTAssertFalse(interceptor.hasBufferedURLs, label)
            XCTAssertTrue(secondaryChannel.postedURLs.isEmpty, label)
            XCTAssertEqual(secondaryChannel.postedRequests, 0, label)
            XCTAssertTrue(sleeps.value.isEmpty, label)
        }
    }

    func testSecondaryLaunchPlainReopenWithoutGetURLStillActivatesRunningInstance() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = LockedTestState<[Duration]>([])
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
            sleeps.withLock { $0.append(duration) }
        }
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let interceptor = EarlyURLInterceptor()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = start
        var waitPolls = 0
        var drainPolls = 0

        SecondaryLaunchHandler.handleSecondaryLaunch(
            interceptor: interceptor,
            now: { currentTime },
            pumpNextEvent: { until in
                if until == .distantPast {
                    drainPolls += 1
                    return false
                }
                waitPolls += 1
                currentTime = until
                return false
            },
            forwardURL: { secondary.forwardURLToPrimary($0) },
            activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
        )

        XCTAssertGreaterThan(waitPolls, 1)
        XCTAssertEqual(
            currentTime.timeIntervalSince(start),
            SecondaryLaunchHandler.defaultWaitDuration,
            accuracy: 0.0001
        )
        XCTAssertEqual(drainPolls, 0)
        XCTAssertFalse(interceptor.hasReceivedGetURLEvent)
        XCTAssertTrue(secondaryChannel.postedURLs.isEmpty)
        XCTAssertEqual(secondaryChannel.postedRequests, SingleInstanceGate.activationAttempts)
        XCTAssertEqual(
            sleeps.value,
            Array(
                repeating: SingleInstanceGate.activationRetryDelay,
                count: SingleInstanceGate.activationAttempts - 1
            )
        )
    }

    func testSecondaryLaunchDrainsMultiURLBatchAndForwardsAllValidURLsWithoutActivating() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = LockedTestState<[Duration]>([])
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL) { duration in
            sleeps.withLock { $0.append(duration) }
        }
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let url1 = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2F1")!
        let url2 = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp%2F2")!
        let url3 = URL(string: "KONTEXT://run?action=openInVSCode&token=abc&target=%2Ftmp%2F3")!
        let url4 = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2F4")!
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)

        enum QueuedStep {
            case unrelatedEvent
            case getURL(String, returnsEvent: Bool)
        }

        var pendingDrainQueue: [QueuedStep] = [
            .unrelatedEvent,
            .getURL(url2.absoluteString, returnsEvent: true),
            .getURL("https://example.com/ignored", returnsEvent: true),
            .getURL(oversizedURL.absoluteString, returnsEvent: true),
            .getURL(url3.absoluteString, returnsEvent: true),
            .getURL(url4.absoluteString, returnsEvent: false)
        ]

        let interceptor = EarlyURLInterceptor()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = start
        var waitPolls = 0
        var drainPolls = 0

        SecondaryLaunchHandler.handleSecondaryLaunch(
            interceptor: interceptor,
            now: { currentTime },
            pumpNextEvent: { until in
                if until == .distantPast {
                    drainPolls += 1
                    guard !pendingDrainQueue.isEmpty else {
                        return false
                    }
                    switch pendingDrainQueue.removeFirst() {
                    case .unrelatedEvent:
                        return true
                    case let .getURL(urlString, returnsEvent):
                        interceptor.handleGetURL(
                            self.makeGetURLEvent(urlString: urlString),
                            withReplyEvent: NSAppleEventDescriptor.null()
                        )
                        return returnsEvent
                    }
                }

                waitPolls += 1
                currentTime = until
                interceptor.handleGetURL(
                    self.makeGetURLEvent(urlString: url1.absoluteString),
                    withReplyEvent: NSAppleEventDescriptor.null()
                )
                return true
            },
            forwardURL: { secondary.forwardURLToPrimary($0) },
            activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
        )

        XCTAssertEqual(waitPolls, 1)
        XCTAssertLessThan(
            currentTime.timeIntervalSince(start),
            SecondaryLaunchHandler.defaultWaitDuration
        )
        XCTAssertEqual(drainPolls, 7)
        XCTAssertEqual(secondaryChannel.postedURLs, [url1, url2, url3, url4])
        XCTAssertEqual(secondaryChannel.postedRequests, 0)
        XCTAssertTrue(sleeps.value.isEmpty)
    }

    func testSecondaryLaunchRejectedFirstEventStillDrainsFollowingValidBatchURL() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL)
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let validURL = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fvalid")!
        let interceptor = EarlyURLInterceptor()
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        var deliveredFollowUp = false

        SecondaryLaunchHandler.handleSecondaryLaunch(
            interceptor: interceptor,
            now: { currentTime },
            pumpNextEvent: { until in
                if until == .distantPast {
                    guard !deliveredFollowUp else {
                        return false
                    }
                    deliveredFollowUp = true
                    interceptor.handleGetURL(
                        self.makeGetURLEvent(urlString: validURL.absoluteString),
                        withReplyEvent: NSAppleEventDescriptor.null()
                    )
                    return true
                }
                currentTime = until
                interceptor.handleGetURL(
                    self.makeGetURLEvent(urlString: "https://example.com/rejected"),
                    withReplyEvent: NSAppleEventDescriptor.null()
                )
                return true
            },
            forwardURL: { secondary.forwardURLToPrimary($0) },
            activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
        )

        XCTAssertEqual(secondaryChannel.postedURLs, [validURL])
        XCTAssertEqual(secondaryChannel.postedRequests, 0)
    }

    func testSecondaryLaunchDrainCapsContinuousEventFlood() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let primary = try makeGate(channel: ActivationChannelSpy(), lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let secondary = try makeGate(channel: secondaryChannel, lockURL: lockURL)
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let initialURL = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fflood")!
        let interceptor = EarlyURLInterceptor()
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        var drainPolls = 0

        SecondaryLaunchHandler.handleSecondaryLaunch(
            interceptor: interceptor,
            now: { currentTime },
            pumpNextEvent: { until in
                if until == .distantPast {
                    drainPolls += 1
                    return true
                }
                currentTime = until
                interceptor.handleGetURL(
                    self.makeGetURLEvent(urlString: initialURL.absoluteString),
                    withReplyEvent: NSAppleEventDescriptor.null()
                )
                return true
            },
            forwardURL: { secondary.forwardURLToPrimary($0) },
            activateRunningInstance: { secondary.requestActivationOfRunningInstance() }
        )

        XCTAssertEqual(drainPolls, SecondaryLaunchHandler.defaultMaxPendingEventsToDrain)
        XCTAssertEqual(secondaryChannel.postedURLs, [initialURL])
        XCTAssertEqual(secondaryChannel.postedRequests, 0)
    }

    func testOversizedURLIsNotForwardedOrBufferedBySingleInstanceGate() throws {
        let lockURL = try makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        let channel = ActivationChannelSpy()
        let primary = try makeGate(channel: channel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondary = try makeGate(channel: channel, lockURL: lockURL)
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
        let gate = try makeGate(channel: channel, lockURL: blocker.appendingPathComponent("instance.lock"))

        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertEqual(channel.postedURLs, [])
        XCTAssertFalse(channel.isObserving)
        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
    }

    func testEarlyActivationRequestsCoalesceIntoOneDelivery() throws {
        let channel = ActivationChannelSpy()
        let gate = try makeGate(channel: channel)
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

    func testClaimIsStableWhenAskedAgain() throws {
        let channel = ActivationChannelSpy()
        let gate = try makeGate(channel: channel)

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(channel.activationObserverCount, 1)
        XCTAssertEqual(channel.forwardedURLObserverCount, 1)
    }

    func testAttachingForwardedURLHandlerDrainsQueueFilesMissedBeforeNotification() throws {
        let supportDirectory = try makeTempDirectory(prefix: "kontext-gate-cold-start")
        let lockURL = supportDirectory.appendingPathComponent("instance.lock")
        let pendingDirectory = supportDirectory.appendingPathComponent("pending-urls", isDirectory: true)
        let spy = NotificationCenterSpy()
        let activationName = Notification.Name("test.activate.\(UUID().uuidString)")
        let makeRealGate = {
            SingleInstanceGate(
                lock: InstanceLock(url: lockURL),
                channel: DistributedActivationChannel(
                    name: activationName,
                    forwardedURLName: KontextConstants.forwardedURLNotification,
                    center: spy,
                    pendingURLsDirectory: pendingDirectory
                ),
                sleep: { _ in }
            )
        }

        let primary = makeRealGate()
        let secondary = makeRealGate()
        XCTAssertEqual(primary.claimSession(), .primary)
        XCTAssertEqual(secondary.claimSession(), .secondary)

        let missedURL = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        secondary.forwardURLToPrimary(missedURL)
        XCTAssertEqual(spy.postedNotifications.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).count, 1)

        // Attaching a handler on a non-primary gate must not drain the primary's queue.
        var secondaryReceived: [URL] = []
        secondary.onForwardedURL = { secondaryReceived.append($0) }
        XCTAssertTrue(secondaryReceived.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).count, 1)

        // Intentionally do not deliver the distributed notification before attaching the handler.
        var received: [URL] = []
        primary.onForwardedURL = { received.append($0) }
        XCTAssertEqual(received, [missedURL])
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty,
            "Attaching onForwardedURL must drain and remove queued files left by missed cold-start notifications"
        )

        // A delayed notification or handler re-attachment must not deliver the URL a second time.
        spy.deliver(KontextConstants.forwardedURLNotification)
        primary.onForwardedURL = { received.append($0) }
        XCTAssertEqual(received, [missedURL])
    }

    private func makeGetURLEvent(urlString: String?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kInternetEventClass),
            eventID: AEEventID(kAEGetURL),
            targetDescriptor: NSAppleEventDescriptor.null(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if let urlString {
            event.setParam(
                NSAppleEventDescriptor(string: urlString),
                forKeyword: AEKeyword(keyDirectObject)
            )
        }
        return event
    }

    private func makeGate(
        channel: ActivationChannelSpy,
        lockURL: URL? = nil,
        sleep: @escaping @Sendable (Duration) -> Void = { _ in }
    ) throws -> SingleInstanceGate {
        let url = try lockURL
            ?? makeTempDirectory(prefix: "kontext-gate").appendingPathComponent("instance.lock")
        return SingleInstanceGate(
            lock: InstanceLock(url: url),
            channel: channel,
            sleep: sleep
        )
    }
}

final class DistributedActivationChannelTests: XCTestCase {
    func testForwardedURLUsesPrivateQueueFileAndPayloadFreeNotification() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let primaryChannel = makeChannel(center: spy, pendingDirectory: pendingDirectory)
        let recorder = LockedTestState<[URL]>([])
        primaryChannel.observeForwardedURLs { url in
            recorder.withLock { $0.append(url) }
        }
        XCTAssertTrue(spy.postedNotifications.isEmpty)
        XCTAssertTrue(recorder.value.isEmpty)

        let secondaryChannel = makeChannel(center: spy, pendingDirectory: pendingDirectory)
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
        XCTAssertTrue(recorder.value.isEmpty, "Delivery happens only after the notification arrives")

        let entries = try FileManager.default.contentsOfDirectory(
            at: pendingDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(entries.count, 1)
        let pendingFile = try XCTUnwrap(entries.first)
        XCTAssertEqual(pendingFile.pathExtension, "url")
        XCTAssertNotNil(UUID(uuidString: pendingFile.deletingPathExtension().lastPathComponent))
        XCTAssertEqual(try posixPermissions(at: pendingFile), 0o600)
        XCTAssertEqual(try String(contentsOf: pendingFile, encoding: .utf8), url.absoluteString)

        XCTAssertEqual(try posixPermissions(at: pendingDirectory), 0o700)

        spy.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertEqual(recorder.value, [url])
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
        let channel = makeChannel(center: spy, pendingDirectory: pendingDirectory)
        let recorder = LockedTestState<[URL]>([])
        channel.observeForwardedURLs { url in
            recorder.withLock { $0.append(url) }
        }

        XCTAssertEqual(recorder.value, [url])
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

        let swapError = LockedTestState<Error?>(nil)
        let queue = ForwardedURLQueue(
            directoryURL: queuePath,
            onDirectoryOpened: {
                do {
                    try FileManager.default.moveItem(at: queuePath, to: relocatedOriginal)
                    try FileManager.default.moveItem(at: replacementDirectory, to: queuePath)
                } catch {
                    swapError.withLock { $0 = $0 ?? error }
                }
            }
        )

        let url = URL(string: "kontext://run?action=createFile&token=abc&target=%2Ftmp")!
        try queue.enqueue(url)
        XCTAssertNil(swapError.value)

        XCTAssertEqual(
            try posixPermissions(at: queuePath),
            0o755,
            "Swapped directory at queue path must not be chmodded"
        )
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: queuePath.path).isEmpty,
            "Swapped directory at queue path must not receive any files"
        )

        XCTAssertEqual(
            try posixPermissions(at: relocatedOriginal),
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
        XCTAssertEqual(try posixPermissions(at: publishedFile), 0o600)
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

        XCTAssertEqual(
            try posixPermissions(at: victimDirectory),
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

        let enqueuedRecorder = LockedTestState<[URL]>([])
        let drainedRecorder = LockedTestState<[URL]>([])
        let writeErrors = LockedTestState<Error?>(nil)
        let writersDone = LockedTestState(false)

        let writersGroup = DispatchGroup()
        let drainerGroup = DispatchGroup()

        drainerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let drainer = ForwardedURLQueue(directoryURL: pendingDirectory)
            while !writersDone.value {
                for url in drainer.drain() {
                    drainedRecorder.withLock { $0.append(url) }
                }
                usleep(1_000)
            }
            for url in drainer.drain() {
                drainedRecorder.withLock { $0.append(url) }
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
                        enqueuedRecorder.withLock { $0.append(url) }
                    } catch {
                        writeErrors.withLock { $0 = $0 ?? error }
                    }
                }
                writersGroup.leave()
            }
        }

        let writersResult = writersGroup.wait(timeout: .now() + 10)
        writersDone.withLock { $0 = true }
        let drainerResult = drainerGroup.wait(timeout: .now() + 10)

        XCTAssertEqual(writersResult, .success, "Writers did not finish before timeout")
        XCTAssertEqual(drainerResult, .success, "Drainer did not finish before timeout")
        guard writersResult == .success, drainerResult == .success else {
            return
        }

        XCTAssertNil(writeErrors.value)
        let enqueued = enqueuedRecorder.value
        let drained = drainedRecorder.value
        XCTAssertEqual(enqueued.count, writerCount * urlsPerWriter)
        XCTAssertEqual(drained.count, enqueued.count, "Every successful write must be delivered exactly once")
        XCTAssertEqual(Set(drained), Set(enqueued))

        let remainingEntries = try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path)
        XCTAssertTrue(
            remainingEntries.isEmpty,
            "No .tmp or .url files should remain after final drain, found: \(remainingEntries)"
        )
    }

    func testDrainRejectsQueueDirectoryWithGroupOrOtherPermissionsUntilTightened() throws {
        let pendingDirectory = makePendingDirectory()
        let queue = ForwardedURLQueue(directoryURL: pendingDirectory)
        let url = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp%2Fperm-check")!
        try queue.enqueue(url)

        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: pendingDirectory.path
            )
        }

        let entries = try FileManager.default.contentsOfDirectory(
            at: pendingDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(entries.count, 1)
        let pendingFile = try XCTUnwrap(entries.first)
        XCTAssertEqual(try posixPermissions(at: pendingFile), 0o600)

        for insecureMode: mode_t in [0o750, 0o705, 0o755] {
            try FileManager.default.setAttributes(
                [.posixPermissions: Int(insecureMode)],
                ofItemAtPath: pendingDirectory.path
            )
            XCTAssertEqual(try posixPermissions(at: pendingDirectory), insecureMode)
            XCTAssertTrue(
                queue.drain().isEmpty,
                "drain() must reject pending-urls/ with mode \(String(insecureMode, radix: 8))"
            )
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: pendingFile.path),
                "drain() must leave queued .url files untouched when pending-urls/ has mode \(String(insecureMode, radix: 8))"
            )
        }

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: pendingDirectory.path
        )
        XCTAssertEqual(try posixPermissions(at: pendingDirectory), 0o700)
        XCTAssertEqual(queue.drain(), [url])
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile.path))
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

        let unrelatedTempFile = pendingDirectory.appendingPathComponent(".not-a-uuid.tmp")
        try Data("unrelated".utf8).write(to: unrelatedTempFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: staleTempDate],
            ofItemAtPath: unrelatedTempFile.path
        )

        let drained = queue.drain()

        XCTAssertEqual(drained, [privateURL])

        XCTAssertFalse(FileManager.default.fileExists(atPath: privateFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: overlyBroadFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTempFile.path))

        XCTAssertTrue(FileManager.default.fileExists(atPath: freshTempFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempSymlinkTarget.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: urlSymlinkTarget.path))
        XCTAssertEqual(try lstatItem(at: tempSymlink).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try lstatItem(at: urlSymlink).st_mode & S_IFMT, S_IFLNK)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedTempFile.path))
    }

    func testForwardedURLAtExact256KiBEnqueuesNotifiesAndDrains() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let primaryChannel = makeChannel(center: spy, pendingDirectory: pendingDirectory)
        let recorder = LockedTestState<[URL]>([])
        primaryChannel.observeForwardedURLs { url in
            recorder.withLock { $0.append(url) }
        }

        let secondaryChannel = makeChannel(center: spy, pendingDirectory: pendingDirectory)
        let exactURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes)
        secondaryChannel.postForwardedURL(exactURL)

        XCTAssertEqual(spy.postedNotifications.count, 1)
        spy.deliver(KontextConstants.forwardedURLNotification)
        XCTAssertEqual(recorder.value, [exactURL])
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path).isEmpty
        )
    }

    func testOversizedForwardedURLIsRejectedBeforeQueueingOrPostingNotification() throws {
        let pendingDirectory = makePendingDirectory()
        let spy = NotificationCenterSpy()
        let secondaryChannel = makeChannel(center: spy, pendingDirectory: pendingDirectory)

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

    func testReObservingActivationAndForwardedURLsRemovesPriorObservers() throws {
        let pendingDirectory = makePendingDirectory()
        let center = TrackingNotificationCenterSpy()
        let activationName = Notification.Name("test.activate.\(UUID().uuidString)")
        let channel = DistributedActivationChannel(
            name: activationName,
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: center,
            pendingURLsDirectory: pendingDirectory
        )

        let firstActivations = LockedTestState(0)
        let secondActivations = LockedTestState(0)
        channel.observeActivationRequests {
            firstActivations.withLock { $0 += 1 }
        }
        XCTAssertEqual(center.activeObserverCount(for: activationName), 1)
        XCTAssertEqual(center.removedObserverCount, 0)

        channel.observeActivationRequests {
            secondActivations.withLock { $0 += 1 }
        }
        XCTAssertEqual(center.activeObserverCount(for: activationName), 1)
        XCTAssertEqual(center.removedObserverCount, 1)

        center.deliver(activationName)
        XCTAssertEqual(firstActivations.value, 0, "Replaced activation observer must not fire")
        XCTAssertEqual(secondActivations.value, 1)

        let firstURLs = LockedTestState<[URL]>([])
        let secondURLs = LockedTestState<[URL]>([])
        channel.observeForwardedURLs { url in
            firstURLs.withLock { $0.append(url) }
        }
        XCTAssertEqual(center.activeObserverCount(for: KontextConstants.forwardedURLNotification), 1)
        XCTAssertEqual(center.removedObserverCount, 1)

        channel.observeForwardedURLs { url in
            secondURLs.withLock { $0.append(url) }
        }
        XCTAssertEqual(center.activeObserverCount(for: KontextConstants.forwardedURLNotification), 1)
        XCTAssertEqual(center.removedObserverCount, 2)

        let url = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp")!
        try ForwardedURLQueue(directoryURL: pendingDirectory).enqueue(url)
        center.deliver(KontextConstants.forwardedURLNotification)

        XCTAssertTrue(firstURLs.value.isEmpty, "Replaced forwarded-URL observer must not fire")
        XCTAssertEqual(secondURLs.value, [url])
    }

    func testEnqueueRejectsRootDirectoryAsUnavailableQueueDirectory() {
        let queue = ForwardedURLQueue(directoryURL: URL(fileURLWithPath: "/", isDirectory: true))
        let url = URL(string: "kontext://run?action=copyPath&token=abc&target=%2Ftmp")!
        XCTAssertThrowsError(try queue.enqueue(url)) { error in
            XCTAssertEqual(error as? ForwardedURLQueue.QueueError, .unavailableQueueDirectory)
        }
    }

    private func makeChannel(
        center: NotificationCenterSpy,
        pendingDirectory: URL
    ) -> DistributedActivationChannel {
        DistributedActivationChannel(
            name: Notification.Name("test.activate"),
            forwardedURLName: KontextConstants.forwardedURLNotification,
            center: center,
            pendingURLsDirectory: pendingDirectory
        )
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

private final class TrackingNotificationCenterSpy: InstanceNotificationCenter, Sendable {
    private struct State {
        var activeByToken: [ObjectIdentifier: Notification.Name?] = [:]
        var removedCount = 0
    }

    private let inner = NotificationCenterSpy()
    private let state = LockedTestState(State())

    var removedObserverCount: Int {
        state.value.removedCount
    }

    func activeObserverCount(for name: Notification.Name) -> Int {
        state.value.activeByToken.values.filter { $0 == name }.count
    }

    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        let token = inner.addObserver(forName: name, object: object, queue: queue, using: block)
        state.withLock { $0.activeByToken[ObjectIdentifier(token)] = name }
        return token
    }

    func removeObserver(_ observer: Any) {
        if let object = observer as? NSObject {
            state.withLock {
                if $0.activeByToken.removeValue(forKey: ObjectIdentifier(object)) != nil {
                    $0.removedCount += 1
                }
            }
        }
        inner.removeObserver(observer)
    }

    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    ) {
        inner.postNotificationName(
            name,
            object: object,
            userInfo: userInfo,
            deliverImmediately: deliverImmediately
        )
    }

    func deliver(_ name: Notification.Name) {
        inner.deliver(name)
    }
}
