import Darwin
import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

final class FinderExtensionManagerTests: XCTestCase {
    private let extensionIdentifier = KontextConstants.extensionBundleIdentifier
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "KontextTests.FinderExtensionManager.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { [suiteName] in
            if let suiteName {
                UserDefaults().removePersistentDomain(forName: suiteName)
            }
        }
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        try super.tearDownWithError()
    }

    // MARK: - currentStatus

    func testCurrentStatusParsesEnabledOutput() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    dev.gotacat.Kontext.FinderSync(26.12.17.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n"
        ))
        let manager = makeManager(runner: runner)

        XCTAssertEqual(manager.currentStatus(), .enabled)
        XCTAssertEqual(
            runner.invocations,
            [
                .init(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-m", "-v", "-i", extensionIdentifier]
                )
            ]
        )
    }

    func testCurrentStatusParsesDisabledOutput() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "-    dev.gotacat.Kontext.FinderSync(26.12.17.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n"
        ))
        let manager = makeManager(runner: runner)

        XCTAssertEqual(manager.currentStatus(), .disabled)
    }

    func testCurrentStatusParsesEmptyAndUnmatchedOutputAsNotRegistered() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(exitCode: 0, standardOutput: ""))
        let manager = makeManager(runner: runner)

        XCTAssertEqual(manager.currentStatus(), .notRegistered)

        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    com.example.OtherExtension(1.0)\tUUID\t/Applications/Other.app/Contents/PlugIns/Other.appex\n"
        ))
        XCTAssertEqual(manager.currentStatus(), .notRegistered)
    }

    func testCurrentStatusReturnsUnknownWhenRunnerFails() {
        let runner = ProcessRunnerSpy()
        runner.setThrowOnRun(true)
        let manager = makeManager(runner: runner)

        XCTAssertEqual(manager.currentStatus(), .unknown)

        let failingRunner = ProcessRunnerSpy()
        failingRunner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let failingManager = makeManager(runner: failingRunner)
        XCTAssertEqual(failingManager.currentStatus(), .unknown)
    }

    func testCurrentStatusMatchesCurrentCopyRegardlessOfLineOrderForConflictingFlags() {
        let installedBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let devBundleURL = URL(fileURLWithPath: "/Users/example/dist/Kontext.app", isDirectory: true)

        let installedDisabled = "-    \(extensionIdentifier)(26.12.17.1)\tUUID-1\t2026-12-17 12:00:00 +0000\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
        let installedUnflagged = "     \(extensionIdentifier)(26.12.17.1)\tUUID-1\t2026-12-17 12:00:00 +0000\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
        let devEnabled = "+    \(extensionIdentifier)(26.12.18.1)\tUUID-2\t2026-12-18 12:00:00 +0000\t/Users/example/dist/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"

        // + vs - in both orders
        for output in [
            "\(installedDisabled)\n\(devEnabled)\n",
            "\(devEnabled)\n\(installedDisabled)\n"
        ] {
            let installedRunner = ProcessRunnerSpy()
            installedRunner.enqueue(ProcessResult(exitCode: 0, standardOutput: output))
            XCTAssertEqual(
                makeManager(runner: installedRunner, appBundleURL: installedBundleURL).currentStatus(),
                .disabled
            )

            let devRunner = ProcessRunnerSpy()
            devRunner.enqueue(ProcessResult(exitCode: 0, standardOutput: output))
            XCTAssertEqual(
                makeManager(runner: devRunner, appBundleURL: devBundleURL).currentStatus(),
                .enabled
            )
        }

        // + vs absent flag sign in both orders (absent sign must be .unknown, never .disabled or .enabled)
        for output in [
            "\(installedUnflagged)\n\(devEnabled)\n",
            "\(devEnabled)\n\(installedUnflagged)\n"
        ] {
            let installedRunner = ProcessRunnerSpy()
            installedRunner.enqueue(ProcessResult(exitCode: 0, standardOutput: output))
            XCTAssertEqual(
                makeManager(runner: installedRunner, appBundleURL: installedBundleURL).currentStatus(),
                .unknown
            )

            let devRunner = ProcessRunnerSpy()
            devRunner.enqueue(ProcessResult(exitCode: 0, standardOutput: output))
            XCTAssertEqual(
                makeManager(runner: devRunner, appBundleURL: devBundleURL).currentStatus(),
                .enabled
            )
        }
    }

    func testCurrentStatusDoesNotClaimEnabledWhenOnlyAnotherCopyIsRegistered() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Users/example/dist/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n"
        ))
        let manager = makeManager(
            runner: runner,
            appBundleURL: URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        )

        XCTAssertEqual(manager.currentStatus(), .notRegistered)
    }

    func testCurrentStatusMatchesBundlePathWithSpacesAndCanonicalization() throws {
        let spacedBundleURL = URL(
            fileURLWithPath: "/Users/example/My Apps/Kontext Copy.app",
            isDirectory: true
        )
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t2026-12-18 12:00:00 +0000\t/Users/example/My Apps/Kontext Copy.app/Contents/PlugIns/KontextFinderSync.appex\n"
        ))
        let manager = makeManager(runner: runner, appBundleURL: spacedBundleURL)
        XCTAssertEqual(manager.currentStatus(), .enabled)

        // Canonicalization: dot segments, trailing slash, and symlinked /tmp -> /private/tmp
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kontext Path Test \(UUID().uuidString)", isDirectory: true)
        let realAppURL = tempRoot.appendingPathComponent("Real/Kontext.app", isDirectory: true)
        let realAppexURL = realAppURL.appendingPathComponent(
            FinderExtensionManager.appExtensionRelativePath,
            isDirectory: true
        )
        let symlinkParent = tempRoot.appendingPathComponent("Link", isDirectory: true)
        let symlinkAppURL = symlinkParent.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createDirectory(at: realAppexURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: symlinkParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkAppURL, withDestinationURL: realAppURL)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let canonicalRunner = ProcessRunnerSpy()
        canonicalRunner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t\(realAppexURL.path)/\n"
        ))
        let canonicalManager = makeManager(
            runner: canonicalRunner,
            appBundleURL: symlinkParent.appendingPathComponent("./Kontext.app", isDirectory: true)
        )
        XCTAssertEqual(canonicalManager.currentStatus(), .enabled)
    }

    func testCurrentStatusIgnoresForeignPrefixBundleIDAndPathMentions() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: [
                "+    \(extensionIdentifier).extra(26.12.18.1)\tUUID-1\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex",
                "+    com.example.OtherExtension(1.0)\tUUID-2\t/Users/example/\(extensionIdentifier)/Other.appex",
                "/Users/example/\(extensionIdentifier)/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
            ].joined(separator: "\n") + "\n"
        ))
        let manager = makeManager(runner: runner)

        XCTAssertEqual(manager.currentStatus(), .notRegistered)
    }

    func testCurrentStatusHandlesUnknownAndAbsentFlagsAndMinimalPathlessOutput() {
        // Unknown flag signs
        for flag in ["!", "?", "="] {
            let runner = ProcessRunnerSpy()
            runner.enqueue(ProcessResult(
                exitCode: 0,
                standardOutput: "\(flag)    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n"
            ))
            XCTAssertEqual(makeManager(runner: runner).currentStatus(), .unknown)
        }

        // Absent flag sign is .unknown, never .disabled
        let unflaggedRunner = ProcessRunnerSpy()
        unflaggedRunner.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "     \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n"
        ))
        XCTAssertEqual(makeManager(runner: unflaggedRunner).currentStatus(), .unknown)

        // Minimal single-line output without path preserves unambiguous behavior
        let minimalEnabled = ProcessRunnerSpy()
        minimalEnabled.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "+    \(extensionIdentifier)(26.12.18.1)\n"
        ))
        XCTAssertEqual(makeManager(runner: minimalEnabled).currentStatus(), .enabled)

        let minimalDisabled = ProcessRunnerSpy()
        minimalDisabled.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "-    \(extensionIdentifier)(26.12.18.1)\n"
        ))
        XCTAssertEqual(makeManager(runner: minimalDisabled).currentStatus(), .disabled)

        let minimalUnflagged = ProcessRunnerSpy()
        minimalUnflagged.enqueue(ProcessResult(
            exitCode: 0,
            standardOutput: "     \(extensionIdentifier)(26.12.18.1)\n"
        ))
        XCTAssertEqual(makeManager(runner: minimalUnflagged).currentStatus(), .unknown)

        // Ambiguous multi-line output without paths returns .unknown
        for ambiguousOutput in [
            "+    \(extensionIdentifier)(26.12.18.1)\n-    \(extensionIdentifier)(26.12.17.1)\n",
            "-    \(extensionIdentifier)(26.12.17.1)\n+    \(extensionIdentifier)(26.12.18.1)\n",
            "+    \(extensionIdentifier)(26.12.18.1)\n+    \(extensionIdentifier)(26.12.17.1)\n"
        ] {
            let runner = ProcessRunnerSpy()
            runner.enqueue(ProcessResult(exitCode: 0, standardOutput: ambiguousOutput))
            XCTAssertEqual(makeManager(runner: runner).currentStatus(), .unknown)
        }
    }

    // MARK: - registerAndEnable

    func testRegisterAndEnableRunsLsregisterPluginkitAddAndEnableInOrder() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        try manager.registerAndEnable(appBundleURL: appBundleURL)

        let appexURL = appBundleURL.appendingPathComponent(
            "Contents/PlugIns/KontextFinderSync.appex",
            isDirectory: true
        )
        XCTAssertEqual(
            runner.invocations,
            [
                .init(
                    executablePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                    arguments: ["-f", appBundleURL.path]
                ),
                .init(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-a", appexURL.path]
                ),
                .init(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-e", "use", "-i", extensionIdentifier]
                )
            ]
        )
    }

    func testRegisterAndEnableStopsAndThrowsOnCommandFailure() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(exitCode: 2, standardOutput: ""))
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertThrowsError(try manager.registerAndEnable(appBundleURL: appBundleURL)) { error in
            XCTAssertEqual(
                error as? FinderExtensionManagerError,
                .commandFailed(step: .registerAppBundle, exitCode: 2)
            )
        }
        XCTAssertEqual(runner.invocations.count, 1)
    }

    func testRegisterAndEnableErrorsExcludePathsAndDistinguishSteps() {
        let marker = "secret-user-downloads-marker"
        let appBundleURL = URL(fileURLWithPath: "/Users/\(marker)/Downloads/Kontext.app", isDirectory: true)

        let scenarios: [([ProcessResult], FinderExtensionManagerError.Step, Int32)] = [
            ([ProcessResult(exitCode: 2)], .registerAppBundle, 2),
            ([ProcessResult(exitCode: 0), ProcessResult(exitCode: 3)], .addExtension, 3),
            ([ProcessResult(exitCode: 0), ProcessResult(exitCode: 0), ProcessResult(exitCode: 4)], .enableExtension, 4)
        ]

        for (results, expectedStep, expectedExitCode) in scenarios {
            let runner = ProcessRunnerSpy()
            for result in results {
                runner.enqueue(result)
            }
            let manager = makeManager(runner: runner)

            XCTAssertThrowsError(try manager.registerAndEnable(appBundleURL: appBundleURL)) { error in
                XCTAssertEqual(
                    error as? FinderExtensionManagerError,
                    .commandFailed(step: expectedStep, exitCode: expectedExitCode)
                )
                for representation in [String(describing: error), String(reflecting: error), error.localizedDescription] {
                    XCTAssertFalse(representation.contains(marker))
                    XCTAssertFalse(representation.contains("Kontext.app"))
                    XCTAssertFalse(representation.contains("KontextFinderSync.appex"))
                    XCTAssertFalse(representation.contains(FinderExtensionManager.lsregisterPath))
                    XCTAssertFalse(representation.contains(FinderExtensionManager.pluginkitPath))
                }
            }
        }
    }

    // MARK: - ensureRegisteredIfNeeded

    func testAutoRegistrationRunsWhenStoredVersionDiffersAndStoresVersion() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))

        let registered = try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: appBundleURL
        )

        XCTAssertTrue(registered)
        XCTAssertEqual(runner.invocations.count, 3)
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Applications/Kontext.app"
        )
    }

    func testAutoRegistrationSkipsWhenStoredVersionAndPathAreUnchanged() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        defaults.set(
            "26.12.17.1|/Applications/Kontext.app",
            forKey: FinderExtensionManager.lastRegisteredVersionKey
        )

        let registered = try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: appBundleURL
        )

        XCTAssertFalse(registered)
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testAutoRegistrationRunsAgainWhenVersionChanges() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        defaults.set(
            "26.12.16.1|/Applications/Kontext.app",
            forKey: FinderExtensionManager.lastRegisteredVersionKey
        )

        let registered = try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: appBundleURL
        )

        XCTAssertTrue(registered)
        XCTAssertEqual(runner.invocations.count, 3)
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Applications/Kontext.app"
        )
    }

    func testAutoRegistrationRunsAgainForSameVersionAtDifferentBundlePath() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let installedURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let movedURL = URL(fileURLWithPath: "/Users/example/Downloads/Kontext.app", isDirectory: true)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: installedURL
        ))
        XCTAssertEqual(runner.invocations.count, 3)
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Applications/Kontext.app"
        )

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: movedURL
        ))
        XCTAssertEqual(runner.invocations.count, 6)
        XCTAssertEqual(
            runner.invocations[3],
            .init(
                executablePath: FinderExtensionManager.lsregisterPath,
                arguments: ["-f", movedURL.path]
            )
        )
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Users/example/Downloads/Kontext.app"
        )

        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: movedURL
        ))
        XCTAssertEqual(runner.invocations.count, 6)
    }

    func testAutoRegistrationDoesNotPersistMarkerForVolumeOrTranslocatedBundle() throws {
        let paths = [
            "/Volumes/Kontext/Kontext.app",
            "/private/var/folders/example/AppTranslocation/ABC/d/Kontext.app"
        ]
        for path in paths {
            defaults.removeObject(forKey: FinderExtensionManager.lastRegisteredVersionKey)
            let runner = ProcessRunnerSpy()
            let manager = makeManager(runner: runner)
            let appBundleURL = URL(fileURLWithPath: path, isDirectory: true)

            XCTAssertTrue(
                try manager.ensureRegisteredIfNeeded(
                    currentVersion: "26.12.17.1",
                    appBundleURL: appBundleURL
                ),
                "Registration still runs for \(path)"
            )
            XCTAssertEqual(runner.invocations.count, 3)
            XCTAssertNil(
                defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
                "Marker must not be persisted for \(path)"
            )

            XCTAssertTrue(
                try manager.ensureRegisteredIfNeeded(
                    currentVersion: "26.12.17.1",
                    appBundleURL: appBundleURL
                ),
                "Unpersisted marker makes the next launch register again for \(path)"
            )
            XCTAssertEqual(runner.invocations.count, 6)
            XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))
        }
    }

    func testTemporaryVolumeCopyInvalidatesInstalledMarkerSoInstalledCopyReRegisters() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let installedURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let dmgURL = URL(fileURLWithPath: "/Volumes/Kontext/Kontext.app", isDirectory: true)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: installedURL
        ))
        XCTAssertEqual(runner.invocations.count, 3)
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Applications/Kontext.app"
        )

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: dmgURL
        ))
        XCTAssertEqual(runner.invocations.count, 6)
        XCTAssertNil(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "Registering a DMG copy must clear the previous installed marker"
        )

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: installedURL
        ))
        XCTAssertEqual(runner.invocations.count, 9)
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.17.1|/Applications/Kontext.app"
        )
    }

    func testAutoRegistrationSkipsCompletelyWhenSmokeSkipEnvironmentIsSet() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(
            runner: runner,
            environment: ["KONTEXT_SMOKE_SKIP_REGISTRATION": "1"]
        )
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        let registered = try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: appBundleURL
        )

        XCTAssertFalse(registered)
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))
    }

    func testAutoRegistrationDoesNotStoreVersionWhenRegistrationFails() {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertThrowsError(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.17.1",
            appBundleURL: appBundleURL
        ))
        XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))
    }

    func testOpenExtensionSettingsURLPointsToLoginItemsAndExtensions() {
        XCTAssertEqual(
            FinderExtensionManager.loginItemsSettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        )
    }

    func testAutoRegistrationTimeoutDoesNotPersistMarkerAndAllowsRetry() throws {
        let runner = ProcessRunnerSpy()
        runner.setErrorOnRun(SystemProcessRunnerError.timedOut)
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertEqual(manager.currentStatus(), .unknown)
        XCTAssertThrowsError(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.18.1",
            appBundleURL: appBundleURL
        )) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
            XCTAssertFalse(error.localizedDescription.isEmpty)
            XCTAssertFalse(error.localizedDescription.contains("lsregister"))
            XCTAssertFalse(error.localizedDescription.contains("pluginkit"))
        }
        XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))

        runner.setErrorOnRun(nil)
        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(
            currentVersion: "26.12.18.1",
            appBundleURL: appBundleURL
        ))
        XCTAssertEqual(
            defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey),
            "26.12.18.1|/Applications/Kontext.app"
        )
    }

    // MARK: - SystemProcessRunner

    func testSystemProcessRunnerTimesOutHangingSubprocessAndRecoversOnNextCall() throws {
        let runner = SystemProcessRunner(timeout: 0.25, terminationGracePeriod: 0.1)
        let start = Date()

        XCTAssertThrowsError(try runner.run(executablePath: "/bin/sleep", arguments: ["30"])) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
            let message = error.localizedDescription
            XCTAssertFalse(message.isEmpty)
            XCTAssertFalse(message.contains("/bin/sleep"))
            XCTAssertFalse(message.contains("30"))
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "Timed-out subprocess must not block for the child's full sleep")

        let recovered = try runner.run(executablePath: "/bin/echo", arguments: ["recovered"])
        XCTAssertEqual(recovered, ProcessResult(exitCode: 0, standardOutput: "recovered\n"))
    }

    func testSystemProcessRunnerEscalatesToSIGKILLWhenChildIgnoresSIGTERM() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-sigkill")
        let pidFileURL = tempDir.appendingPathComponent("child.pid")
        let runner = SystemProcessRunner(timeout: 0.3, terminationGracePeriod: 0.1)
        let start = Date()

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "echo $$ > \"$1\"; trap '' TERM; exec /bin/sleep 30", "_", pidFileURL.path]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0)

        let pidText = try String(contentsOf: pidFileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try XCTUnwrap(pid_t(pidText))
        XCTAssertEqual(Darwin.kill(childPID, 0), -1)
        XCTAssertEqual(errno, ESRCH, "Child process ignoring SIGTERM must be terminated via SIGKILL")
    }

    func testSystemProcessRunnerBoundsPipeDrainWhenDescendantHoldsStdoutOpen() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-held-pipe")
        let pidFileURL = tempDir.appendingPathComponent("descendant.pid")
        addTeardownBlock {
            if let text = try? String(contentsOf: pidFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let bgPID = pid_t(text),
               bgPID > 0
            {
                _ = Darwin.kill(bgPID, SIGKILL)
            }
        }

        let runner = SystemProcessRunner(timeout: 0.25, terminationGracePeriod: 0.1)
        let start = Date()

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "printf partial; /bin/sleep 5 & echo $! > \"$1\"", "_", pidFileURL.path]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "Pipe draining must stay bounded when a descendant holds stdout open")
    }

    func testSystemProcessRunnerCapturesLargeStdoutWithoutPipeDeadlock() throws {
        let runner = SystemProcessRunner(timeout: 5.0, terminationGracePeriod: 0.1)
        let expectedByteCount = 200 * 1024

        let result = try runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=200 2>/dev/null | tr '\\0' 'A'"]
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.standardOutput.utf8.count, expectedByteCount)
        XCTAssertEqual(result.standardOutput, String(repeating: "A", count: expectedByteCount))
    }

    // MARK: - Helpers

    private func makeManager(
        runner: ProcessRunnerSpy,
        environment: [String: String] = [:],
        appBundleURL: URL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
    ) -> FinderExtensionManager {
        FinderExtensionManager(
            runner: runner,
            userDefaults: defaults,
            environment: environment,
            extensionBundleIdentifier: extensionIdentifier,
            appBundleURL: appBundleURL
        )
    }
}

private struct ProcessInvocation: Equatable, Sendable {
    let executablePath: String
    let arguments: [String]
}

private enum ProcessRunnerSpyError: Error {
    case launchFailed
}

private final class ProcessRunnerSpy: ProcessRunning, @unchecked Sendable {
    private let mutex = NSLock()
    private var recordedInvocations: [ProcessInvocation] = []
    private var queuedResults: [ProcessResult] = []
    private var defaultResult = ProcessResult(exitCode: 0)
    private var errorToThrow: Error?

    var invocations: [ProcessInvocation] {
        mutex.lock()
        defer { mutex.unlock() }
        return recordedInvocations
    }

    func enqueue(_ result: ProcessResult) {
        mutex.lock()
        queuedResults.append(result)
        mutex.unlock()
    }

    func setThrowOnRun(_ value: Bool) {
        setErrorOnRun(value ? ProcessRunnerSpyError.launchFailed : nil)
    }

    func setErrorOnRun(_ error: Error?) {
        mutex.lock()
        errorToThrow = error
        mutex.unlock()
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        mutex.lock()
        recordedInvocations.append(
            ProcessInvocation(executablePath: executablePath, arguments: arguments)
        )
        let error = errorToThrow
        let result: ProcessResult
        if queuedResults.isEmpty {
            result = defaultResult
        } else {
            result = queuedResults.removeFirst()
        }
        mutex.unlock()

        if let error {
            throw error
        }
        return result
    }
}
