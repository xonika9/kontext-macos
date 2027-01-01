import Darwin
import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

final class FinderExtensionManagerTests: XCTestCase {
    private let extensionIdentifier = KontextConstants.extensionBundleIdentifier
    private let defaults = InMemoryUserDefaults()

    // MARK: - currentStatus

    func testCurrentStatusParsesPlugInKitOutput() throws {
        let installedBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let devBundleURL = URL(fileURLWithPath: "/Users/example/dist/Kontext.app", isDirectory: true)
        let spacedBundleURL = URL(fileURLWithPath: "/Users/example/My Apps/Kontext Copy.app", isDirectory: true)

        let tempRoot = try makeTempDirectory(prefix: "Kontext Path Test")
        let realAppURL = try makeFakeAppBundle(in: tempRoot.appendingPathComponent("Real", isDirectory: true))
        let realAppexURL = FinderExtensionManager.appExtensionURL(in: realAppURL)
        let symlinkParent = tempRoot.appendingPathComponent("Link", isDirectory: true)
        let symlinkAppURL = symlinkParent.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkAppURL, withDestinationURL: realAppURL)

        let installedDisabled = "-    \(extensionIdentifier)(26.12.17.1)\tUUID-1\t2026-12-17 12:00:00 +0000\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
        let installedUnflagged = "     \(extensionIdentifier)(26.12.17.1)\tUUID-1\t2026-12-17 12:00:00 +0000\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
        let devEnabled = "+    \(extensionIdentifier)(26.12.18.1)\tUUID-2\t2026-12-18 12:00:00 +0000\t/Users/example/dist/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"

        let cases: [
            (name: String, exitCode: Int32, output: String, runError: Error?, appBundleURL: URL, expected: FinderExtensionManager.Status)
        ] = [
            ("enabled", 0, "+    \(extensionIdentifier)(26.12.17.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .enabled),
            ("disabled", 0, "-    \(extensionIdentifier)(26.12.17.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .disabled),
            ("empty", 0, "", nil, installedBundleURL, .notRegistered),
            ("unmatched", 0, "+    com.example.OtherExtension(1.0)\tUUID\t/Applications/Other.app/Contents/PlugIns/Other.appex\n", nil, installedBundleURL, .notRegistered),
            ("runner error", 0, "", CocoaError(.executableLoad), installedBundleURL, .unknown),
            ("failing exit code", 1, "", nil, installedBundleURL, .unknown),
            ("installedDis first, installed", 0, "\(installedDisabled)\n\(devEnabled)\n", nil, installedBundleURL, .disabled),
            ("dev first, installed", 0, "\(devEnabled)\n\(installedDisabled)\n", nil, installedBundleURL, .disabled),
            ("installedDis first, dev", 0, "\(installedDisabled)\n\(devEnabled)\n", nil, devBundleURL, .enabled),
            ("dev first, dev", 0, "\(devEnabled)\n\(installedDisabled)\n", nil, devBundleURL, .enabled),
            ("installedUnflagged first, installed", 0, "\(installedUnflagged)\n\(devEnabled)\n", nil, installedBundleURL, .unknown),
            ("dev first, installedUnflagged", 0, "\(devEnabled)\n\(installedUnflagged)\n", nil, installedBundleURL, .unknown),
            ("installedUnflagged first, dev", 0, "\(installedUnflagged)\n\(devEnabled)\n", nil, devBundleURL, .enabled),
            ("dev first, installedUnflagged dev", 0, "\(devEnabled)\n\(installedUnflagged)\n", nil, devBundleURL, .enabled),
            ("only another copy", 0, "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Users/example/dist/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .notRegistered),
            ("bundle path with spaces", 0, "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t2026-12-18 12:00:00 +0000\t/Users/example/My Apps/Kontext Copy.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, spacedBundleURL, .enabled),
            ("canonicalized symlink path", 0, "+    \(extensionIdentifier)(26.12.18.1)\tUUID\t\(realAppexURL.path)/\n", nil, symlinkParent.appendingPathComponent("./Kontext.app", isDirectory: true), .enabled),
            ("foreign prefix and path mentions", 0, [
                "+    \(extensionIdentifier).extra(26.12.18.1)\tUUID-1\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex",
                "+    com.example.OtherExtension(1.0)\tUUID-2\t/Users/example/\(extensionIdentifier)/Other.appex",
                "/Users/example/\(extensionIdentifier)/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
            ].joined(separator: "\n") + "\n", nil, installedBundleURL, .notRegistered),
            ("unknown flag", 0, "!    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .unknown),
            ("unknown flag ?", 0, "?    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .unknown),
            ("unknown flag =", 0, "=    \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .unknown),
            ("absent flag", 0, "     \(extensionIdentifier)(26.12.18.1)\tUUID\t/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex\n", nil, installedBundleURL, .unknown),
            ("minimal enabled", 0, "+    \(extensionIdentifier)(26.12.18.1)\n", nil, installedBundleURL, .enabled),
            ("minimal disabled", 0, "-    \(extensionIdentifier)(26.12.18.1)\n", nil, installedBundleURL, .disabled),
            ("minimal unflagged", 0, "     \(extensionIdentifier)(26.12.18.1)\n", nil, installedBundleURL, .unknown),
            ("ambiguous enabled then disabled", 0, "+    \(extensionIdentifier)(26.12.18.1)\n-    \(extensionIdentifier)(26.12.17.1)\n", nil, installedBundleURL, .unknown),
            ("ambiguous disabled then enabled", 0, "-    \(extensionIdentifier)(26.12.17.1)\n+    \(extensionIdentifier)(26.12.18.1)\n", nil, installedBundleURL, .unknown),
            ("ambiguous enabled twice", 0, "+    \(extensionIdentifier)(26.12.18.1)\n+    \(extensionIdentifier)(26.12.17.1)\n", nil, installedBundleURL, .unknown)
        ]

        for testCase in cases {
            let runner = ProcessRunnerSpy()
            runner.enqueue(ProcessResult(exitCode: testCase.exitCode, standardOutput: testCase.output))
            runner.runError = testCase.runError
            let manager = makeManager(runner: runner, appBundleURL: testCase.appBundleURL)

            XCTAssertEqual(manager.currentStatus(), testCase.expected, testCase.name)
            let expectedInvocation = ProcessInvocation(
                executablePath: "/usr/bin/pluginkit",
                arguments: ["-m", "-v", "-i", extensionIdentifier]
            )
            XCTAssertEqual(runner.invocations, [expectedInvocation], testCase.name)
        }
    }

    // MARK: - registerAndEnable

    func testRegisterAndEnableRunsLsregisterPluginkitAddAndEnableInOrder() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        try manager.registerAndEnable(appBundleURL: appBundleURL)

        let appexURL = appBundleURL.appending(path: "Contents/PlugIns/KontextFinderSync.appex", directoryHint: .isDirectory)
        XCTAssertEqual(
            runner.invocations,
            [
                ProcessInvocation(
                    executablePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                    arguments: ["-f", appBundleURL.path]
                ),
                ProcessInvocation(executablePath: "/usr/bin/pluginkit", arguments: ["-a", appexURL.path]),
                ProcessInvocation(executablePath: "/usr/bin/pluginkit", arguments: ["-e", "use", "-i", extensionIdentifier])
            ]
        )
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
                for fragment in [
                    marker,
                    "Kontext.app",
                    "KontextFinderSync.appex",
                    FinderExtensionManager.lsregisterPath,
                    FinderExtensionManager.pluginkitPath
                ] {
                    assertErrorExcludesMarker(error, marker: fragment)
                }
            }
            XCTAssertEqual(runner.invocations.count, results.count, "Registration must stop at the failed step")
        }
    }

    // MARK: - ensureRegisteredIfNeeded

    func testAutoRegistrationRunsOnFirstLaunchSkipsWhenUnchangedAndRerunsWhenVersionOrPathChanges() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let installedURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let movedURL = URL(fileURLWithPath: "/Users/example/Downloads/Kontext.app", isDirectory: true)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 3)

        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 3)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 6)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: movedURL))
        XCTAssertEqual(runner.invocations.count, 9)
        XCTAssertEqual(
            runner.invocations[6],
            .init(executablePath: FinderExtensionManager.lsregisterPath, arguments: ["-f", movedURL.path])
        )

        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: movedURL))
        XCTAssertEqual(runner.invocations.count, 9)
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
                try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: appBundleURL),
                "Registration still runs for \(path)"
            )
            XCTAssertEqual(runner.invocations.count, 3)

            XCTAssertTrue(
                try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: appBundleURL),
                "Unpersisted marker makes the next launch register again for \(path)"
            )
            XCTAssertEqual(runner.invocations.count, 6)
        }
    }

    func testTemporaryVolumeCopyInvalidatesInstalledMarkerSoInstalledCopyReRegisters() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(runner: runner)
        let installedURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let dmgURL = URL(fileURLWithPath: "/Volumes/Kontext/Kontext.app", isDirectory: true)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 3)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: dmgURL))
        XCTAssertEqual(runner.invocations.count, 6)

        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 9)
        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: installedURL))
        XCTAssertEqual(runner.invocations.count, 9)
    }

    func testAutoRegistrationSkipsCompletelyWhenSmokeSkipEnvironmentIsSet() throws {
        let runner = ProcessRunnerSpy()
        let manager = makeManager(
            runner: runner,
            environment: ["KONTEXT_SMOKE_SKIP_REGISTRATION": "1"]
        )
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let registered = try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: appBundleURL)

        XCTAssertFalse(registered)
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertNil(defaults.string(forKey: FinderExtensionManager.lastRegisteredVersionKey))
    }

    func testAutoRegistrationDoesNotStoreVersionWhenRegistrationFails() throws {
        let runner = ProcessRunnerSpy()
        runner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertThrowsError(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: appBundleURL))
        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.17.1", appBundleURL: appBundleURL))
    }

    func testOpenExtensionSettingsURLPointsToLoginItemsAndExtensions() {
        XCTAssertEqual(FinderExtensionManager.loginItemsSettingsURL.absoluteString, "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    }

    func testAutoRegistrationTimeoutDoesNotPersistMarkerAndAllowsRetry() throws {
        let runner = ProcessRunnerSpy()
        runner.runError = SystemProcessRunnerError.timedOut
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertEqual(manager.currentStatus(), .unknown)
        XCTAssertThrowsError(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL)) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
            XCTAssertFalse(error.localizedDescription.isEmpty)
            XCTAssertFalse(error.localizedDescription.contains("lsregister"))
            XCTAssertFalse(error.localizedDescription.contains("pluginkit"))
        }

        runner.runError = nil
        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL))
        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL))
    }

    func testRecordSuccessfulRegistrationPersistsMarkerAndSkipsTranslocatedPaths() throws {
        let runner = ProcessRunnerSpy()
        let defaults = InMemoryUserDefaults()
        let installedURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let dmgURL = URL(fileURLWithPath: "/Volumes/Kontext/Kontext.app", isDirectory: true)
        let manager = FinderExtensionManager(
            runner: runner,
            userDefaults: defaults,
            environment: [:],
            extensionBundleIdentifier: extensionIdentifier,
            appBundleURL: installedURL
        )

        manager.recordSuccessfulRegistration(currentVersion: "26.12.18.1", appBundleURL: installedURL)
        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: installedURL))

        manager.recordSuccessfulRegistration(currentVersion: "26.12.19.1", appBundleURL: dmgURL)
        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: installedURL))
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testAutoAndManualRegistrationOperationsAreSerialized() throws {
        let runner = BlockingProcessRunner()
        let manager = FinderExtensionManager(
            runner: runner,
            userDefaults: InMemoryUserDefaults(),
            environment: [:],
            extensionBundleIdentifier: extensionIdentifier,
            appBundleURL: URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        )
        let bundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)
        let autoDone = DispatchSemaphore(value: 0)
        var manualStarted = false
        let manualDone = DispatchSemaphore(value: 0)
        var joinedAuto = false
        var joinedManual = false
        defer {
            runner.open()
            if !joinedAuto {
                XCTAssertEqual(
                    autoDone.wait(timeout: .now() + 5),
                    .success,
                    "Timed out waiting for automatic registration worker during teardown"
                )
            }
            if manualStarted && !joinedManual {
                XCTAssertEqual(
                    manualDone.wait(timeout: .now() + 5),
                    .success,
                    "Timed out waiting for manual registration worker during teardown"
                )
            }
        }

        DispatchQueue.global().async {
            _ = try? manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: bundleURL)
            autoDone.signal()
        }
        guard runner.firstCallStarted.wait(timeout: .now() + 5) == .success else {
            return XCTFail("Automatic registration never started")
        }
        manualStarted = true
        DispatchQueue.global().async {
            try? manager.registerAndEnable(appBundleURL: bundleURL)
            manualDone.signal()
        }
        XCTAssertEqual(
            runner.secondCallStarted.wait(timeout: .now() + 0.2),
            .timedOut,
            "Manual registration must wait for the in-flight automatic registration"
        )
        runner.open()
        joinedAuto = true
        XCTAssertEqual(autoDone.wait(timeout: .now() + 5), .success)
        joinedManual = true
        XCTAssertEqual(manualDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(runner.maxActiveCount, 1)
        XCTAssertEqual(runner.totalInvocations, 6)
    }

    // MARK: - SystemProcessRunner

    func testSystemProcessRunnerTimesOutHangingSubprocessAndRecoversOnNextCall() throws {
        let runner = SystemProcessRunner(timeout: 0.5, terminationGracePeriod: 0.5)
        let start = Date()

        XCTAssertThrowsError(try runner.run(executablePath: "/bin/sleep", arguments: ["30"])) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
            let message = error.localizedDescription
            XCTAssertFalse(message.isEmpty)
            XCTAssertFalse(message.contains("/bin/sleep"))
            XCTAssertFalse(message.contains("30"))
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 5.0, "Timed-out subprocess must not block for the child's full sleep")

        let recovered = try runner.run(executablePath: "/bin/echo", arguments: ["recovered"])
        XCTAssertEqual(recovered, ProcessResult(exitCode: 0, standardOutput: "recovered\n"))
    }

    func testSystemProcessRunnerEscalatesToSIGKILLWhenChildIgnoresSIGTERM() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-sigkill")
        let pidFileURL = tempDir.appendingPathComponent("child.pid")
        defer { Self.killRecordedPIDIfAlive(at: pidFileURL) }

        let runner = SystemProcessRunner(timeout: 1.5, terminationGracePeriod: 0.5)
        let start = Date()

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: [
                    "-c",
                    "trap '' TERM; printf '%s\\n' \"$$\" > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; exec /bin/sleep 30",
                    "_",
                    pidFileURL.path
                ]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 8.0)

        let pidText = try String(contentsOf: pidFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try XCTUnwrap(pid_t(pidText))
        Self.assertProcessExited(childPID, timeout: 3.0)
    }

    func testSystemProcessRunnerBoundsPipeDrainWhenDescendantHoldsStdoutOpen() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-held-pipe")
        let pidFileURL = tempDir.appendingPathComponent("descendant.pid")
        defer { Self.killRecordedPIDIfAlive(at: pidFileURL) }

        let runner = SystemProcessRunner(timeout: 1.0, terminationGracePeriod: 0.5)
        let start = Date()

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: [
                    "-c",
                    "printf partial; /bin/sleep 30 & bg=$!; printf '%s\\n' \"$bg\" > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"",
                    "_",
                    pidFileURL.path
                ]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .timedOut)
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 8.0, "Pipe draining must stay bounded when a descendant holds stdout open")
    }

    func testSystemProcessRunnerCapturesLargeStdoutWithoutPipeDeadlock() throws {
        let runner = SystemProcessRunner(timeout: 5.0, terminationGracePeriod: 0.5)
        let expectedByteCount = 200 * 1024

        let result = try runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=200 2>/dev/null | tr '\\0' 'A'"]
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.standardOutput.utf8.count, expectedByteCount)
        XCTAssertEqual(result.standardOutput, String(repeating: "A", count: expectedByteCount))
    }

    func testSystemProcessRunnerAcceptsStdoutAtExactMaxOutputBytes() throws {
        let limit = 70 * 1024
        let runner = SystemProcessRunner(
            timeout: 5.0,
            terminationGracePeriod: 0.5,
            maxOutputBytes: limit
        )

        let result = try runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=70 2>/dev/null | tr '\\0' 'A'"]
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.standardOutput.utf8.count, limit)
        XCTAssertEqual(result.standardOutput, String(repeating: "A", count: limit))
    }

    func testSystemProcessRunnerRejectsStdoutExceedingMaxOutputBytesAndTerminatesChild() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-output-limit")
        let pidFileURL = tempDir.appendingPathComponent("child.pid")
        defer { Self.killRecordedPIDIfAlive(at: pidFileURL) }

        let secretMarker = "secret-stdout-payload-marker"
        let limit = 1024
        let runner = SystemProcessRunner(
            timeout: 15.0,
            terminationGracePeriod: 0.5,
            maxOutputBytes: limit
        )
        let start = Date()

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: [
                    "-c",
                    "printf '%s\\n' \"$$\" > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; printf '%s' \"$2\"; dd if=/dev/zero bs=1024 count=1 2>/dev/null | tr '\\0' 'B'; exec /bin/sleep 30",
                    "_",
                    pidFileURL.path,
                    secretMarker
                ]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .outputTooLarge)
            XCTAssertFalse(error.localizedDescription.isEmpty)
            for fragment in [secretMarker, "/bin/sh", pidFileURL.path] {
                assertErrorExcludesMarker(error, marker: fragment)
            }
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 8.0, "Overflowing subprocess must be terminated promptly instead of waiting for timeout")

        let pidText = try String(contentsOf: pidFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try XCTUnwrap(pid_t(pidText))
        Self.assertProcessExited(childPID, timeout: 3.0)

        let recovered = try runner.run(executablePath: "/bin/echo", arguments: ["recovered"])
        XCTAssertEqual(recovered, ProcessResult(exitCode: 0, standardOutput: "recovered\n"))
    }

    func testSystemProcessRunnerRejectsImmediateExitStdoutExceedingMaxOutputBytes() throws {
        let secretMarker = "secret-fast-exit-marker"
        let limit = 1024
        let runner = SystemProcessRunner(
            timeout: 5.0,
            terminationGracePeriod: 0.5,
            maxOutputBytes: limit
        )

        XCTAssertThrowsError(
            try runner.run(
                executablePath: "/bin/sh",
                arguments: [
                    "-c",
                    "printf '%s' \"$1\"; dd if=/dev/zero bs=1024 count=1 2>/dev/null | tr '\\0' 'C'",
                    "_",
                    secretMarker
                ]
            )
        ) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .outputTooLarge)
            for fragment in [secretMarker, "/bin/sh"] {
                assertErrorExcludesMarker(error, marker: fragment)
            }
        }
    }

    func testCurrentStatusReturnsUnknownAndRegistrationRetriesWhenOutputExceedsLimit() throws {
        let runner = ProcessRunnerSpy()
        runner.runError = SystemProcessRunnerError.outputTooLarge
        let manager = makeManager(runner: runner)
        let appBundleURL = URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true)

        XCTAssertEqual(manager.currentStatus(), .unknown)
        XCTAssertThrowsError(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL)) { error in
            XCTAssertEqual(error as? SystemProcessRunnerError, .outputTooLarge)
            for fragment in ["lsregister", "pluginkit", appBundleURL.path] {
                assertErrorExcludesMarker(error, marker: fragment)
            }
        }

        runner.runError = nil
        XCTAssertTrue(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL))
        XCTAssertFalse(try manager.ensureRegisteredIfNeeded(currentVersion: "26.12.18.1", appBundleURL: appBundleURL))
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

    private static func killRecordedPIDIfAlive(at pidFileURL: URL) {
        for candidate in [pidFileURL, pidFileURL.appendingPathExtension("tmp")] {
            guard let text = try? String(contentsOf: candidate, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  let pid = pid_t(text),
                  pid > 0
            else {
                continue
            }
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    private static func assertProcessExited(
        _ pid: pid_t,
        timeout: TimeInterval = 3.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastResult: Int32 = 0
        var lastError: Int32 = 0
        while true {
            lastResult = Darwin.kill(pid, 0)
            lastError = errno
            if lastResult == -1 && lastError == ESRCH {
                return
            }
            if Date() >= deadline {
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(lastResult, -1, "Child process \(pid) must not remain alive", file: file, line: line)
        XCTAssertEqual(lastError, ESRCH, "Child process \(pid) must be gone (ESRCH)", file: file, line: line)
    }
}

private final class BlockingProcessRunner: ProcessRunning, @unchecked Sendable {
    let firstCallStarted = DispatchSemaphore(value: 0)
    let secondCallStarted = DispatchSemaphore(value: 0)

    private let condition = NSCondition()
    private var isOpen = false
    private var activeCount = 0
    private var maxActive = 0
    private var invocations = 0

    var maxActiveCount: Int {
        condition.lock()
        defer { condition.unlock() }
        return maxActive
    }

    var totalInvocations: Int {
        condition.lock()
        defer { condition.unlock() }
        return invocations
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        condition.lock()
        invocations += 1
        let call = invocations
        activeCount += 1
        maxActive = max(maxActive, activeCount)
        condition.unlock()

        if call == 1 {
            firstCallStarted.signal()
        } else if call == 2 {
            secondCallStarted.signal()
        }

        let deadline = Date().addingTimeInterval(10)
        var timedOut = false
        condition.lock()
        while !isOpen {
            if !condition.wait(until: deadline) {
                timedOut = !isOpen
                break
            }
        }
        activeCount -= 1
        condition.unlock()
        if timedOut {
            XCTFail("Timed out waiting for BlockingProcessRunner to open")
        }
        return ProcessResult(exitCode: 0)
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}
