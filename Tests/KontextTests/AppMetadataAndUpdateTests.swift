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
    private let genericFailure = UpdateReport.failed(
        message: "Couldn't check for updates. Try again later."
    )
    private let connectivityFailure = UpdateReport.failed(
        message: "Couldn't download the update. Check your connection."
    )
    private let readDataFailure = UpdateReport.failed(
        message: "Couldn't read the update information."
    )
    private let authenticityFailure = UpdateReport.failed(
        message: "Couldn't verify the update's authenticity."
    )

    func testAbsenceOfAnUpdateIsNotAFailure() {
        let noUpdateCode = Int(SUError.noUpdateError.rawValue)
        XCTAssertEqual(
            sparkleReport(noUpdateCode),
            .noUpdateFound
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(
                forError: NSError(
                    domain: SUSparkleErrorDomain,
                    code: noUpdateCode
                )
            ),
            .noUpdateFound
        )
    }

    func testUserDismissalReturnsToTheNeutralState() {
        let canceledCode = Int(SUError.installationCanceledError.rawValue)
        let authorizeLaterCode = Int(SUError.installationAuthorizeLaterError.rawValue)
        XCTAssertEqual(
            sparkleReport(canceledCode),
            .cancelledByUser
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(
                forError: NSError(
                    domain: SUSparkleErrorDomain,
                    code: canceledCode
                )
            ),
            .cancelledByUser
        )
        XCTAssertEqual(
            sparkleReport(authorizeLaterCode),
            .cancelledByUser
        )
    }

    func testSpecialCodesOutsideSparkleDomainAreNotTreatedAsSparkleOutcomes() {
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

    func testRunningFromAMountedImageIsExplainedToTheOwner() {
        guard case let .failed(message) = sparkleReport(
            Int(SUError.runningFromDiskImageError.rawValue)
        ) else {
            return XCTFail("Expected a failure report")
        }
        XCTAssertTrue(message.contains("Applications"))
    }

    func testAuthenticityAndDownloadProblemsAreDistinguished() {
        XCTAssertEqual(
            sparkleReport(Int(SUError.signatureError.rawValue)),
            authenticityFailure
        )
        XCTAssertEqual(
            sparkleReport(Int(SUError.downloadError.rawValue)),
            connectivityFailure
        )
    }

    func testInsecureFeedIsReportedSeparatelyFromSignatureProblems() {
        XCTAssertEqual(
            sparkleReport(Int(SUError.insecureFeedURLError.rawValue)),
            .failed(message: "The update feed URL must use HTTPS.")
        )
    }

    func testUnknownCodesFallBackToAGenericMessage() {
        XCTAssertEqual(sparkleReport(99_999), genericFailure)
    }

    func testNoMessageLeaksTechnicalDetail() {
        for code in [0, 1, 3, 1000, 1003, 1005, 2000, 3002, 4005, 5000, 12_345] {
            guard case let .failed(message) = sparkleReport(code) else {
                continue
            }
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }
    }

    func testDirectConnectivityURLErrorsMapToConnectionGuidanceWithoutLeakingDetails() {
        let syntheticURL = "https://updates.example.invalid/feed/appcast.xml?secret=1"
        for code in [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorTimedOut,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorDNSLookupFailed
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
    }

    func testNonConnectivityURLErrorsFallBackToGenericFailure() {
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

    func testNestedConnectivityErrorsInsideSparkleFeedAndDownloadErrorsMapToConnectionGuidance() {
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
    }

    func testFeedParseSignatureAndCancellationErrorsAreNotMaskedByNetworkMapping() {
        let parseWithoutUnderlying = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastParseError.rawValue)
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: parseWithoutUnderlying), readDataFailure)

        let xmlUnderlying = NSError(domain: XMLParser.errorDomain, code: 4)
        let parseWithXMLUnderlying = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastParseError.rawValue),
            userInfo: [NSUnderlyingErrorKey: xmlUnderlying]
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: parseWithXMLUnderlying), readDataFailure)

        let appcastWithoutNetwork = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.appcastError.rawValue)
        )
        XCTAssertEqual(UpdateErrorMapping.report(forError: appcastWithoutNetwork), readDataFailure)

        let offlineUnderlying = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNotConnectedToInternet
        )
        let signatureWithUnderlyingNetwork = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.signatureError.rawValue),
            userInfo: [NSUnderlyingErrorKey: offlineUnderlying]
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: signatureWithUnderlyingNetwork),
            authenticityFailure
        )

        let canceledWithUnderlyingNetwork = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.installationCanceledError.rawValue),
            userInfo: [NSUnderlyingErrorKey: offlineUnderlying]
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(forError: canceledWithUnderlyingNetwork),
            .cancelledByUser
        )
    }

    private func sparkleReport(_ code: Int) -> UpdateReport {
        UpdateErrorMapping.report(
            forErrorCode: code,
            domain: SUSparkleErrorDomain
        )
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
        wait(for: [observed], timeout: 0.1)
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
