import AppKit
import Foundation
import Observation
import Sparkle
import XCTest
@testable import Kontext

final class AppMetadataTests: XCTestCase {
    func testMenuHeaderContainsNameVersionAndDistinctBuild() {
        let cases: [(version: String, build: String, expected: String)] = [
            ("1.2", "7", "Kontext 1.2 (7)"),
            ("1.0", "1.0-beta", "Kontext 1.0 (1.0-beta)")
        ]
        for testCase in cases {
            XCTAssertEqual(
                AppMetadata.menuHeader(
                    info: [
                        "CFBundleShortVersionString": testCase.version,
                        "CFBundleVersion": testCase.build
                    ]
                ),
                testCase.expected
            )
        }
    }

    func testMenuHeaderDoesNotRepeatMatchingCalendarVersion() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "26.12.17.1",
            "CFBundleVersion": "26.12.17.1"
        ]

        XCTAssertEqual(AppMetadata.displayVersion(info: info), "26.12.17.1")
        XCTAssertEqual(AppMetadata.canonicalVersion(info: info), "26.12.17.1")
        XCTAssertEqual(AppMetadata.menuHeader(info: info), "Kontext 26.12.17.1")
    }

    func testMissingMetadataFallsBackToAPlaceholder() {
        XCTAssertEqual(AppMetadata.displayVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.canonicalVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.menuHeader(info: [:]), "Kontext —")
    }
}

final class UpdateErrorMappingTests: XCTestCase {
    private let genericFailure = UpdateReport.failed(message: "Couldn't check for updates. Try again later.")
    private let connectivityFailure = UpdateReport.failed(message: "Couldn't download the update. Check your connection.")
    private let temporaryDirectoryFailure = UpdateReport.failed(
        message: "Couldn't prepare a temporary folder for the update. Check available disk space and try again."
    )
    private let readDataFailure = UpdateReport.failed(message: "Couldn't read the update information.")
    private let authenticityFailure = UpdateReport.failed(message: "Couldn't verify the update's authenticity.")
    private let installationFailure = UpdateReport.failed(message: "Couldn't install the update.")
    private let translocatedFailure = UpdateReport.failed(
        message: "Copy the app to Applications and launch it from there, otherwise updates can't be installed."
    )

    func testSparkleErrorCodesMapToStableReports() {
        let cases: [(code: Int, expected: UpdateReport)] = [
            (Int(SUError.noUpdateError.rawValue), .noUpdateFound),
            (Int(SUError.installationCanceledError.rawValue), .cancelledByUser),
            (Int(SUError.installationAuthorizeLaterError.rawValue), .cancelledByUser),
            (Int(SUError.runningTranslocated.rawValue), translocatedFailure),
            (Int(SUError.resumeAppcastError.rawValue), readDataFailure),
            (Int(SUError.signatureError.rawValue), authenticityFailure),
            (Int(SUError.downloadError.rawValue), connectivityFailure),
            (Int(SUError.temporaryDirectoryError.rawValue), temporaryDirectoryFailure),
            (Int(SUError.insecureFeedURLError.rawValue), .failed(message: "The update feed URL must use HTTPS.")),
            (4000, installationFailure),
            (Int(SUError.installationError.rawValue), installationFailure),
            (4999, installationFailure),
            (5000, genericFailure),
            (99_999, genericFailure)
        ]
        for testCase in cases {
            XCTAssertEqual(sparkleReport(testCase.code), testCase.expected, "code \(testCase.code)")
            XCTAssertEqual(
                UpdateErrorMapping.report(
                    forError: NSError(domain: SUSparkleErrorDomain, code: testCase.code)
                ),
                testCase.expected,
                "NSError code \(testCase.code)"
            )
        }

        guard case let .failed(message) = sparkleReport(
            Int(SUError.runningFromDiskImageError.rawValue)
        ) else {
            return XCTFail("Expected a failure report")
        }
        XCTAssertTrue(message.contains("Applications"))
    }

    func testMessagesNeverLeakTechnicalDetailForAnyDomainOrCode() {
        for code in [0, 1, 3, 1000, 1003, 1005, 2000, 3002, 4005, 5000, 12_345] {
            guard case let .failed(message) = sparkleReport(code) else {
                continue
            }
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }

        for code in [
            Int(SUError.noUpdateError.rawValue),
            Int(SUError.installationCanceledError.rawValue)
        ] {
            let rawDetail = "Raw system failure detail \(code)"
            let strayError = NSError(
                domain: "NSPOSIXErrorDomain",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: rawDetail]
            )
            let report = UpdateErrorMapping.report(forError: strayError)
            XCTAssertEqual(report, genericFailure)
            guard case let .failed(message) = report else {
                return XCTFail("Expected a failure report")
            }
            XCTAssertFalse(message.contains(rawDetail))
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }
    }

    func testURLErrorCodesMapToConnectionGuidanceOnlyForConnectivityFailures() {
        let syntheticURL = "https://updates.example.invalid/feed/appcast.xml?secret=1"
        for code in [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorTimedOut,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorInternationalRoamingOff,
            NSURLErrorCallIsActive,
            NSURLErrorDataNotAllowed
        ] {
            let systemDescription = "Synthetic URLSession failure \(code) for \(syntheticURL)"
            let error = NSError(
                domain: NSURLErrorDomain,
                code: code,
                userInfo: [
                    NSLocalizedDescriptionKey: systemDescription,
                    NSURLErrorFailingURLErrorKey: URL(string: syntheticURL)!
                ]
            )
            let report = UpdateErrorMapping.report(forError: error)
            XCTAssertEqual(report, connectivityFailure)
            XCTAssertEqual(
                UpdateErrorMapping.report(forErrorCode: code, domain: NSURLErrorDomain),
                connectivityFailure
            )
            guard case let .failed(message) = report else {
                return XCTFail("Expected a failure report")
            }
            XCTAssertFalse(message.contains(syntheticURL))
            XCTAssertFalse(message.contains("Synthetic URLSession"))
            XCTAssertFalse(message.contains("\(code)"))
        }

        for code in [
            NSURLErrorBadURL,
            NSURLErrorCancelled,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorCannotParseResponse
        ] {
            let error = NSError(domain: NSURLErrorDomain, code: code)
            XCTAssertEqual(UpdateErrorMapping.report(forError: error), genericFailure)
        }
    }

    func testSparkleFeedDownloadSignatureAndCancellationErrorsPreserveUnderlyingDistinctions() {
        let syntheticURL = "https://updates.example.invalid/appcast.xml"
        for urlCode in [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut] {
            let underlying = NSError(
                domain: NSURLErrorDomain,
                code: urlCode,
                userInfo: [
                    NSLocalizedDescriptionKey: "Raw transport failure \(urlCode)",
                    NSURLErrorFailingURLErrorKey: URL(string: syntheticURL)!
                ]
            )
            for sparkleCode in [
                Int(SUError.appcastError.rawValue),
                Int(SUError.resumeAppcastError.rawValue),
                Int(SUError.downloadError.rawValue)
            ] {
                let wrapped = NSError(
                    domain: SUSparkleErrorDomain,
                    code: sparkleCode,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Outer Sparkle description for \(syntheticURL)",
                        NSUnderlyingErrorKey: underlying
                    ]
                )
                let report = UpdateErrorMapping.report(forError: wrapped)
                XCTAssertEqual(report, connectivityFailure)
                guard case let .failed(message) = report else {
                    return XCTFail("Expected a failure report")
                }
                XCTAssertFalse(message.contains(syntheticURL))
                XCTAssertFalse(message.contains("Raw transport failure"))
                XCTAssertFalse(message.contains("Outer Sparkle description"))
            }
        }

        func sparkleError(_ code: SUError, underlying: NSError? = nil) -> NSError {
            let userInfo = underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:]
            return NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue), userInfo: userInfo)
        }
        let offlineUnderlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let xmlUnderlying = NSError(domain: XMLParser.errorDomain, code: 4)
        let cases: [(String, NSError, UpdateReport)] = [
            ("appcastParseError without underlying", sparkleError(.appcastParseError), readDataFailure),
            ("appcastParseError with XML underlying", sparkleError(.appcastParseError, underlying: xmlUnderlying), readDataFailure),
            ("appcastError without network", sparkleError(.appcastError), readDataFailure),
            ("resumeAppcastError without network", sparkleError(.resumeAppcastError), readDataFailure),
            ("signatureError with network underlying", sparkleError(.signatureError, underlying: offlineUnderlying), authenticityFailure),
            ("installationCanceledError with network underlying", sparkleError(.installationCanceledError, underlying: offlineUnderlying), .cancelledByUser)
        ]
        for (name, error, expected) in cases {
            XCTAssertEqual(UpdateErrorMapping.report(forError: error), expected, name)
        }
    }

    func testNestedAuthenticityErrorPreventsConnectivityOverrideUnderFeedError() {
        let offlineUnderlying = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNotConnectedToInternet
        )

        for authCode in [3000, Int(SUError.signatureError.rawValue), 3999] {
            let authError = NSError(
                domain: SUSparkleErrorDomain,
                code: authCode,
                userInfo: [NSUnderlyingErrorKey: offlineUnderlying]
            )
            for feedCode in [
                Int(SUError.appcastError.rawValue),
                Int(SUError.appcastParseError.rawValue),
                Int(SUError.resumeAppcastError.rawValue)
            ] {
                let outer = NSError(
                    domain: SUSparkleErrorDomain,
                    code: feedCode,
                    userInfo: [NSUnderlyingErrorKey: authError]
                )
                XCTAssertEqual(
                    UpdateErrorMapping.report(forError: outer),
                    readDataFailure,
                    "feedCode=\(feedCode) authCode=\(authCode)"
                )
            }
        }

        let neutralIntermediate = NSError(
            domain: "KontextTestDomain",
            code: 1,
            userInfo: [NSUnderlyingErrorKey: offlineUnderlying]
        )
        let appcastWithNeutralWrapper = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue),
            userInfo: [NSUnderlyingErrorKey: neutralIntermediate]
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: appcastWithNeutralWrapper),
            connectivityFailure
        )
    }

    func testUnderlyingConnectivityTraversalStopsAtDepthLimit() {
        func wrappedAppcastError(intermediateWrappers: Int) -> NSError {
            var current = NSError(
                domain: NSURLErrorDomain,
                code: NSURLErrorNotConnectedToInternet
            )
            for index in 0..<intermediateWrappers {
                current = NSError(
                    domain: "KontextTestDomain",
                    code: index,
                    userInfo: [NSUnderlyingErrorKey: current]
                )
            }
            return NSError(
                domain: SUSparkleErrorDomain,
                code: Int(SUError.appcastError.rawValue),
                userInfo: [NSUnderlyingErrorKey: current]
            )
        }

        XCTAssertEqual(
            UpdateErrorMapping.report(forError: wrappedAppcastError(intermediateWrappers: 7)),
            connectivityFailure
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: wrappedAppcastError(intermediateWrappers: 8)),
            readDataFailure
        )
    }

    func testTemporaryDirectoryErrorMapsToLocalStorageFailureRatherThanConnectivity() {
        let code = Int(SUError.temporaryDirectoryError.rawValue)
        XCTAssertEqual(sparkleReport(code), temporaryDirectoryFailure)
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: NSError(domain: SUSparkleErrorDomain, code: code)),
            temporaryDirectoryFailure
        )

        let offlineUnderlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let wrapped = NSError(
            domain: SUSparkleErrorDomain,
            code: code,
            userInfo: [NSUnderlyingErrorKey: offlineUnderlying]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: wrapped), temporaryDirectoryFailure)
    }

    private func sparkleReport(_ code: Int) -> UpdateReport {
        UpdateErrorMapping.report(forErrorCode: code, domain: SUSparkleErrorDomain)
    }
}

@MainActor
final class UpdateViewModelTests: XCTestCase {
    func testCheckMovesToCheckingAndAsksTheMechanismExactlyOnce() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()

        XCTAssertEqual(model.state, .checking)
        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertFalse(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)
    }

    func testFoundVersionIsShownAndAnotherCheckBecomesPossible() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.foundUpdate(version: "26.12.18.1"))

        XCTAssertEqual(model.state, .available(version: "26.12.18.1"))
        XCTAssertTrue(model.canCheck)
    }

    func testRefocusingAnOpenUpdateSessionKeepsTheFoundVersion() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        checker.sessionInProgress = true
        model.handle(.foundUpdate(version: "26.12.18.1"))
        model.checkForUpdates()

        XCTAssertEqual(model.state, .available(version: "26.12.18.1"))
        XCTAssertTrue(model.canCheck)
        XCTAssertEqual(checker.checkCount, 2)
    }

    func testAbsenceOfAnUpdateIsShownAsUpToDate() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.noUpdateFound)

        XCTAssertEqual(model.state, .upToDate)
    }

    func testDismissalReturnsToTheNeutralState() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.cancelledByUser)

        XCTAssertEqual(model.state, .idle)
    }

    func testUserChoiceMappingCoversChoicesAcrossStages() {
        let stages: [SPUUserUpdateStage] = [.notDownloaded, .downloaded, .installing]
        for stage in stages {
            XCTAssertEqual(
                SparkleUpdaterService.report(forUserChoice: .skip, stage: stage),
                .cancelledByUser,
                "skip at stage \(stage.rawValue)"
            )
            XCTAssertNil(
                SparkleUpdaterService.report(forUserChoice: .install, stage: stage),
                "install at stage \(stage.rawValue)"
            )
        }

        XCTAssertEqual(
            SparkleUpdaterService.report(forUserChoice: .dismiss, stage: .notDownloaded),
            .cancelledByUser
        )
        XCTAssertEqual(
            SparkleUpdaterService.report(forUserChoice: .dismiss, stage: .downloaded),
            .cancelledByUser
        )
        XCTAssertNil(
            SparkleUpdaterService.report(forUserChoice: .dismiss, stage: .installing)
        )
    }

    func testSkippingOrNonInstallingDismissClearsAvailableUpdateToIdle() {
        let cancellingCases: [(choice: SPUUserUpdateChoice, stage: SPUUserUpdateStage)] = [
            (.skip, .notDownloaded),
            (.skip, .downloaded),
            (.skip, .installing),
            (.dismiss, .notDownloaded),
            (.dismiss, .downloaded)
        ]

        for testCase in cancellingCases {
            let checker = UpdateCheckerSpy()
            let model = makeModel(checker: checker)

            model.checkForUpdates()
            model.handle(.foundUpdate(version: "26.12.18.1"))
            XCTAssertEqual(model.state, .available(version: "26.12.18.1"))

            if let report = SparkleUpdaterService.report(
                forUserChoice: testCase.choice,
                stage: testCase.stage
            ) {
                model.handle(report)
            }
            model.handle(.updateCycleFinished)

            XCTAssertEqual(
                model.state,
                .idle,
                "choice=\(testCase.choice.rawValue) stage=\(testCase.stage.rawValue)"
            )
            XCTAssertTrue(model.canCheck)
        }
    }

    func testInstallAndInstallingDismissPreserveAvailableUpdateState() {
        let preservingCases: [(choice: SPUUserUpdateChoice, stage: SPUUserUpdateStage)] = [
            (.install, .notDownloaded),
            (.install, .downloaded),
            (.install, .installing),
            (.dismiss, .installing)
        ]

        for testCase in preservingCases {
            let checker = UpdateCheckerSpy()
            let model = makeModel(checker: checker)

            model.checkForUpdates()
            model.handle(.foundUpdate(version: "26.12.18.1"))
            XCTAssertEqual(model.state, .available(version: "26.12.18.1"))

            if let report = SparkleUpdaterService.report(
                forUserChoice: testCase.choice,
                stage: testCase.stage
            ) {
                model.handle(report)
            }
            model.handle(.updateCycleFinished)

            XCTAssertEqual(
                model.state,
                .available(version: "26.12.18.1"),
                "choice=\(testCase.choice.rawValue) stage=\(testCase.stage.rawValue)"
            )
            XCTAssertTrue(model.canCheck)
        }
    }

    func testUpdateCycleReportIgnoresBackgroundErrorsAndSurfacesUserErrors() {
        let offlineError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)

        XCTAssertEqual(
            SparkleUpdaterService.report(forUpdateCycle: .updates, error: offlineError),
            .failed(message: "Couldn't download the update. Check your connection.")
        )
        XCTAssertNil(
            SparkleUpdaterService.report(forUpdateCycle: .updatesInBackground, error: offlineError)
        )
        XCTAssertNil(
            SparkleUpdaterService.report(forUpdateCycle: .updateInformation, error: offlineError)
        )

        XCTAssertEqual(
            SparkleUpdaterService.report(forUpdateCycle: .updates, error: nil),
            .updateCycleFinished
        )
        XCTAssertEqual(
            SparkleUpdaterService.report(forUpdateCycle: .updatesInBackground, error: nil),
            .updateCycleFinished
        )
    }

    func testDelegateBridgeCancelsDownloadAndIgnoresBackgroundCheckErrors() {
        var reports: [UpdateReport] = []
        let bridge = SparkleDelegateBridge { reports.append($0) }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )

        let cancelSelector = #selector(SPUUpdaterDelegate.userDidCancelDownload(_:))
        XCTAssertEqual(NSStringFromSelector(cancelSelector), "userDidCancelDownload:")
        XCTAssertTrue(bridge.responds(to: cancelSelector))
        XCTAssertFalse(
            bridge.responds(to: #selector(SPUUpdaterDelegate.updater(_:didAbortWithError:))),
            "didAbortWithError must not be implemented so background errors cannot bypass updateCheck filtering"
        )

        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)
        model.checkForUpdates()
        model.handle(.foundUpdate(version: "26.12.28.1"))
        XCTAssertEqual(model.state, .available(version: "26.12.28.1"))

        // User chooses Install, then cancels during download.
        XCTAssertNil(SparkleUpdaterService.report(forUserChoice: .install, stage: .notDownloaded))
        bridge.userDidCancelDownload(controller.updater)
        bridge.updater(controller.updater, didFinishUpdateCycleFor: .updates, error: nil)
        for report in reports {
            model.handle(report)
        }
        XCTAssertEqual(reports, [.cancelledByUser, .updateCycleFinished])
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canCheck)

        // Background check error must not overwrite existing calm state.
        reports.removeAll()
        model.handle(.noUpdateFound)
        XCTAssertEqual(model.state, .upToDate)

        let offlineError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        bridge.updater(controller.updater, didFinishUpdateCycleFor: .updatesInBackground, error: offlineError)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(model.state, .upToDate)

        // User-initiated check error must be surfaced.
        model.checkForUpdates()
        bridge.updater(controller.updater, didFinishUpdateCycleFor: .updates, error: offlineError)
        for report in reports {
            model.handle(report)
        }
        XCTAssertEqual(model.state, .failed("Couldn't download the update. Check your connection."))
        XCTAssertTrue(model.canCheck)
    }

    func testFailureIsShownAndDoesNotBlockTheNextCheck() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)
        let message = "Couldn't check for updates. Try again later."

        model.checkForUpdates()
        model.handle(.failed(message: message))

        XCTAssertEqual(model.state, .failed(message))
        XCTAssertTrue(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 2)
    }

    func testCheckIsRefusedWhileTheMechanismIsBusy() {
        let checker = UpdateCheckerSpy()
        checker.canCheckForUpdates = false
        let model = makeModel(checker: checker)

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 0)
        XCTAssertEqual(model.state, .idle)
    }

    func testBuildWithoutAnUpdateMechanismSaysSoInsteadOfPretending() {
        let model = UpdateViewModel(
            installedVersion: "1.0",
            canonicalVersion: "1.0.0"
        )

        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(model.state, .failed("Updates aren't available in this build."))
    }

    func testStartupFailureIsShownAndDisablesChecks() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.beginPreparing()
        XCTAssertEqual(model.state, .preparing)
        XCTAssertFalse(model.canCheck)

        model.startupFailed()
        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)
        XCTAssertEqual(model.state, .failed("Couldn't prepare updates. Restart the app."))
    }

    func testCycleFinishingWhileCheckingReturnsToIdle() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.updateCycleFinished)

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canCheck)
    }

    func testCycleEndPreservesResultsAlreadyReceived() {
        let cases: [(UpdateReport, UpdateState)] = [
            (.foundUpdate(version: "26.12.18.1"), .available(version: "26.12.18.1")),
            (.noUpdateFound, .upToDate),
            (
                .failed(message: "Couldn't check for updates. Try again later."),
                .failed("Couldn't check for updates. Try again later.")
            )
        ]

        for (report, expected) in cases {
            let checker = UpdateCheckerSpy()
            let model = makeModel(checker: checker)

            model.checkForUpdates()
            model.handle(report)
            model.handle(.updateCycleFinished)

            XCTAssertEqual(model.state, expected)
            XCTAssertTrue(model.canCheck)
        }
    }

    func testCycleEndOnlyUnlocksTheNextCheckWhenUpdaterIsReady() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        checker.canCheckForUpdates = false
        model.handle(.availabilityChanged(false))
        model.handle(.updateCycleFinished)

        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)

        checker.canCheckForUpdates = true
        model.handle(.availabilityChanged(true))
        XCTAssertTrue(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 2)
    }

    func testMechanismAvailabilityChangesAreObservedWithoutReattaching() {
        let checker = UpdateCheckerSpy()
        checker.canCheckForUpdates = false
        let model = makeModel(checker: checker)
        let observed = expectation(description: "Update button invalidated")
        withObservationTracking {
            _ = model.canCheck
        } onChange: {
            observed.fulfill()
        }
        XCTAssertFalse(model.canCheck)
        model.handle(.availabilityChanged(true))
        wait(for: [observed], timeout: 2.0)
        XCTAssertTrue(model.canCheck)
        model.handle(.availabilityChanged(false))
        XCTAssertFalse(model.canCheck)
    }

    func testInstalledVersionMentionsTheCanonicalFormOnlyWhenItDiffers() {
        let checker = UpdateCheckerSpy()
        XCTAssertEqual(
            makeModel(checker: checker).installedVersionDescription,
            "Version 1.0 (1.0.0) is installed"
        )

        let same = UpdateViewModel(
            installedVersion: "26.12.17.1",
            canonicalVersion: "26.12.17.1"
        )
        XCTAssertEqual(same.installedVersionDescription, "Version 26.12.17.1 is installed")
    }

    private func makeModel(checker: UpdateCheckerSpy) -> UpdateViewModel {
        let model = UpdateViewModel(
            installedVersion: "1.0",
            canonicalVersion: "1.0.0"
        )
        model.attach(checker)
        return model
    }
}

@MainActor
final class UpdaterConfigurationValidationTests: XCTestCase {
    private let validFeedURL = "https://example.com/releases/latest/download/appcast.xml"
    private let validKey32Bytes = Data(repeating: 0x2A, count: 32).base64EncodedString()

    func testAbsentFeedAndKeyIsUnconfigured() throws {
        let info: [String: Any] = [:]

        XCTAssertEqual(AppDelegate.updaterConfigurationStatus(info: info), .unconfigured)

        let delegate = try makeIsolatedAppDelegate()
        delegate.scheduleUpdaterStartup(info: info)
        XCTAssertEqual(delegate.updates.state, .idle)
        XCTAssertFalse(delegate.updates.isAvailable)
        XCTAssertFalse(delegate.updates.canCheck)
    }

    func testPartialConfigurationIsRejectedAsInvalid() throws {
        let cases: [[String: Any]] = [
            ["SUFeedURL": validFeedURL],
            ["SUPublicEDKey": validKey32Bytes],
            ["SUFeedURL": "", "SUPublicEDKey": ""]
        ]

        for info in cases {
            XCTAssertEqual(AppDelegate.updaterConfigurationStatus(info: info), .invalid)

            let delegate = try makeIsolatedAppDelegate()
            delegate.scheduleUpdaterStartup(info: info)
            XCTAssertEqual(
                delegate.updates.state,
                .failed("Couldn't prepare updates. Restart the app.")
            )
            XCTAssertFalse(delegate.updates.isAvailable)
            XCTAssertFalse(delegate.updates.canCheck)
        }
    }

    func testMalformedOrInsecureFeedURLsAreRejected() {
        let badURLs = [
            "http://example.com/appcast.xml",
            " https://example.com/appcast.xml",
            "https://example.com/appcast.xml ",
            "https://example.com/appcast.xml\n",
            "https://example.com/\u{0000}appcast.xml",
            "https:///appcast.xml",
            "https://"
        ]

        for feedURL in badURLs {
            let info: [String: Any] = [
                "SUFeedURL": feedURL,
                "SUPublicEDKey": validKey32Bytes
            ]
            XCTAssertEqual(
                AppDelegate.updaterConfigurationStatus(info: info),
                .invalid,
                "Expected invalid status for feed URL: \(feedURL.debugDescription)"
            )
        }
    }

    func testMalformedOrWrongLengthEdDSAKeysAreRejected() {
        let key31Bytes = Data(repeating: 0x2A, count: 31).base64EncodedString()
        let key33Bytes = Data(repeating: 0x2A, count: 33).base64EncodedString()
        let badKeys = [
            "not-valid-base64!!!",
            " \(validKey32Bytes)",
            "\(validKey32Bytes)\n",
            key31Bytes,
            key33Bytes
        ]

        for publicKey in badKeys {
            let info: [String: Any] = [
                "SUFeedURL": validFeedURL,
                "SUPublicEDKey": publicKey
            ]
            XCTAssertEqual(
                AppDelegate.updaterConfigurationStatus(info: info),
                .invalid,
                "Expected invalid status for key: \(publicKey.debugDescription)"
            )
        }
    }

    func testValidHTTPSFeedAnd32ByteKeyPermitsStartup() throws {
        let info: [String: Any] = [
            "SUFeedURL": validFeedURL,
            "SUPublicEDKey": validKey32Bytes
        ]

        XCTAssertEqual(AppDelegate.updaterConfigurationStatus(info: info), .valid)

        let delegate = try makeIsolatedAppDelegate()
        defer {
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification)
            )
        }
        delegate.scheduleUpdaterStartup(info: info)
        XCTAssertEqual(delegate.updates.state, .preparing)
    }
}
