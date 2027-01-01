import AppKit
import Foundation
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class AppDelegateStartupTests: XCTestCase {
    private let validFeedURL = "https://example.com/releases/latest/download/appcast.xml"
    private let validKey32Bytes = Data(repeating: 0x2A, count: 32).base64EncodedString()
    private let preparationFailureMessage = "Couldn't prepare updates. Restart the app."

    // MARK: - scheduleUpdaterStartup

    func testScheduleUpdaterStartupWithUnconfiguredInfoStaysIdle() throws {
        let delegate = try makeIsolatedAppDelegate()
        defer { terminate(delegate) }

        delegate.scheduleUpdaterStartup(info: [:])

        XCTAssertEqual(delegate.updates.state, .idle)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertFalse(delegate.updates.canCheck)
    }

    func testScheduleUpdaterStartupWithInvalidInfoFailsAndRepeatedCallsRemainNoOp() throws {
        let invalidConfigs: [(name: String, info: [String: Any])] = [
            ("missing key", ["SUFeedURL": validFeedURL]),
            ("missing feed URL", ["SUPublicEDKey": validKey32Bytes]),
            ("empty values", ["SUFeedURL": "", "SUPublicEDKey": ""]),
            ("non-https feed URL", ["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": validKey32Bytes]),
            ("malformed feed URL", ["SUFeedURL": "https:///appcast.xml", "SUPublicEDKey": validKey32Bytes]),
            ("malformed key", ["SUFeedURL": validFeedURL, "SUPublicEDKey": "not-base64!!!"]),
            (
                "wrong-length key",
                ["SUFeedURL": validFeedURL, "SUPublicEDKey": Data(repeating: 0x2A, count: 31).base64EncodedString()]
            ),
            ("non-string values", ["SUFeedURL": 123, "SUPublicEDKey": true])
        ]

        for testCase in invalidConfigs {
            let delegate = try makeIsolatedAppDelegate()
            defer { terminate(delegate) }

            delegate.scheduleUpdaterStartup(info: testCase.info)
            XCTAssertEqual(
                delegate.updates.state,
                .failed(preparationFailureMessage),
                testCase.name
            )
            XCTAssertFalse(delegate.updates.isAvailable, testCase.name)
            XCTAssertFalse(delegate.updates.canCheck, testCase.name)

            delegate.scheduleUpdaterStartup(info: testCase.info)
            XCTAssertEqual(
                delegate.updates.state,
                .failed(preparationFailureMessage),
                "Repeated invalid call should remain failed for \(testCase.name)"
            )
            XCTAssertFalse(delegate.updates.isAvailable, testCase.name)
            XCTAssertFalse(delegate.updates.canCheck, testCase.name)

            delegate.scheduleUpdaterStartup(info: [:])
            XCTAssertEqual(
                delegate.updates.state,
                .failed(preparationFailureMessage),
                "Subsequent unconfigured call should not reset failure for \(testCase.name)"
            )
            XCTAssertFalse(delegate.updates.isAvailable, testCase.name)
            XCTAssertFalse(delegate.updates.canCheck, testCase.name)
        }
    }

    func testScheduleUpdaterStartupWithInvalidInfoIsNoOpAfterWillTerminate() throws {
        let delegate = try makeIsolatedAppDelegate()
        let invalidInfo: [String: Any] = ["SUFeedURL": validFeedURL]

        terminate(delegate)
        delegate.scheduleUpdaterStartup(info: invalidInfo)

        XCTAssertEqual(delegate.updates.state, .idle)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertFalse(delegate.updates.canCheck)
    }

    func testScheduleUpdaterStartupWithInvalidInfoIsNoOpAfterShouldTerminate() throws {
        let delegate = try makeIsolatedAppDelegate(
            replyToTermination: { _ in XCTFail("Immediate termination needs no deferred reply") }
        )
        defer { terminate(delegate) }
        let invalidInfo: [String: Any] = ["SUPublicEDKey": validKey32Bytes]

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
        delegate.scheduleUpdaterStartup(info: invalidInfo)

        XCTAssertEqual(delegate.updates.state, .idle)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertFalse(delegate.updates.canCheck)
    }

    // MARK: - registerExtensionIfNeeded

    func testRegisterExtensionIfNeededReturnsNilWithoutRegisteringAndRefreshesStatusWhenAppexAbsent() async throws {
        let root = try makeTempDirectory(prefix: "kontext-startup-tests")
        let appBundleURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundleURL, withIntermediateDirectories: true)
        let appexURL = FinderExtensionManager.appExtensionURL(in: appBundleURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: appexURL.path))

        let runner = ProcessRunnerSpy()
        runner.enqueue(
            ProcessResult(
                exitCode: 0,
                standardOutput: "-    \(KontextConstants.extensionBundleIdentifier)(26.12.18.1)\tUUID-1\t\(appexURL.path)\n"
            )
        )
        let userDefaults = InMemoryUserDefaults()
        let extensionManager = FinderExtensionManager(
            runner: runner,
            userDefaults: userDefaults,
            // Leave skip flag unset so the test exercises the missing-.appex guard itself.
            environment: [:],
            appBundleURL: appBundleURL
        )

        let delegate = try makeIsolatedAppDelegate(
            root: root,
            extensionManager: extensionManager,
            appBundleURL: appBundleURL
        )
        defer { terminate(delegate) }

        XCTAssertEqual(delegate.settings.extensionStatus, .unknown)

        let registrationTask = delegate.registerExtensionIfNeeded()
        XCTAssertNil(registrationTask)

        await delegate.settings.waitForExtensionStatusRefresh()

        XCTAssertEqual(delegate.settings.extensionStatus, .disabled)
        XCTAssertFalse(delegate.settings.isReloadingExtension)
        XCTAssertNil(delegate.settings.extensionErrorMessage)
        XCTAssertEqual(
            runner.invocations,
            [
                ProcessInvocation(
                    executablePath: FinderExtensionManager.pluginkitPath,
                    arguments: ["-m", "-v", "-i", KontextConstants.extensionBundleIdentifier]
                )
            ]
        )
        XCTAssertNil(userDefaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))
    }

    private func terminate(_ delegate: AppDelegate) {
        delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
    }
}
