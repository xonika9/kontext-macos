import Foundation
import Observation
import XCTest
@testable import Kontext

final class AppMetadataTests: XCTestCase {
    func testMenuHeaderContainsNameVersionAndDistinctBuild() {
        XCTAssertEqual(
            AppMetadata.menuHeader(
                info: [
                    "CFBundleShortVersionString": "1.2",
                    "CFBundleVersion": "7"
                ]
            ),
            "Kontext 1.2 (7)"
        )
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

    func testNonNumericBuildIsNeverHidden() {
        XCTAssertEqual(
            AppMetadata.menuHeader(
                info: [
                    "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1.0-beta"
                ]
            ),
            "Kontext 1.0 (1.0-beta)"
        )
    }

    func testMissingMetadataFallsBackToAPlaceholder() {
        XCTAssertEqual(AppMetadata.displayVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.canonicalVersion(info: [:]), "—")
        XCTAssertEqual(AppMetadata.menuHeader(info: [:]), "Kontext —")
    }

    func testCalendarVersionFormatting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let decemberDate = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))
        )
        XCTAssertEqual(
            AppMetadata.calendarVersion(for: decemberDate, calendar: calendar),
            "26.12.17.1"
        )
        XCTAssertEqual(
            AppMetadata.calendarVersion(for: decemberDate, revision: 2, calendar: calendar),
            "26.12.17.2"
        )

        let januaryDate = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12))
        )
        XCTAssertEqual(
            AppMetadata.calendarVersion(for: januaryDate, calendar: calendar),
            "26.1.5.1"
        )
    }
}

final class UpdateErrorMappingTests: XCTestCase {
    private let genericFailure = UpdateReport.failed(
        message: "Couldn't check for updates. Try again later."
    )

    func testAbsenceOfAnUpdateIsNotAFailure() {
        XCTAssertEqual(
            sparkleReport(UpdateErrorMapping.noUpdateCode),
            .noUpdateFound
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(
                forError: NSError(
                    domain: UpdateErrorMapping.sparkleErrorDomain,
                    code: UpdateErrorMapping.noUpdateCode
                )
            ),
            .noUpdateFound
        )
    }

    func testUserDismissalReturnsToTheNeutralState() {
        XCTAssertEqual(
            sparkleReport(UpdateErrorMapping.installationCanceledCode),
            .cancelledByUser
        )
        XCTAssertEqual(
            UpdateErrorMapping.report(
                forError: NSError(
                    domain: UpdateErrorMapping.sparkleErrorDomain,
                    code: UpdateErrorMapping.installationCanceledCode
                )
            ),
            .cancelledByUser
        )
        XCTAssertEqual(
            sparkleReport(UpdateErrorMapping.installationAuthorizeLaterCode),
            .cancelledByUser
        )
    }

    func testSpecialCodesOutsideSparkleDomainAreNotTreatedAsSparkleOutcomes() {
        for code in [
            UpdateErrorMapping.noUpdateCode,
            UpdateErrorMapping.installationCanceledCode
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
            UpdateErrorMapping.runningFromDiskImageCode
        ) else {
            return XCTFail("Expected a failure report")
        }
        XCTAssertTrue(message.contains("Applications"))
    }

    func testAuthenticityAndDownloadProblemsAreDistinguished() {
        XCTAssertEqual(
            sparkleReport(3001),
            .failed(message: "Couldn't verify the update's authenticity.")
        )
        XCTAssertEqual(
            sparkleReport(2001),
            .failed(message: "Couldn't download the update. Check your connection.")
        )
    }

    func testInsecureFeedIsReportedSeparatelyFromSignatureProblems() {
        XCTAssertEqual(
            sparkleReport(UpdateErrorMapping.insecureFeedURLCode),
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

    private func sparkleReport(_ code: Int) -> UpdateReport {
        UpdateErrorMapping.report(
            forErrorCode: code,
            domain: UpdateErrorMapping.sparkleErrorDomain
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
private final class UpdateCheckerSpy: UpdateChecking {
    var canCheckForUpdates = true
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}
