import AppKit
import Foundation
import Sparkle

@MainActor
final class SparkleUpdaterService: UpdateChecking {
    private let controller: SPUStandardUpdaterController
    private let bridge: SparkleDelegateBridge
    private let report: (UpdateReport) -> Void
    private var availabilityObservation: NSKeyValueObservation?
    private var started = false

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        bridge = SparkleDelegateBridge(report: report)
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )
    }

    func start() throws {
        guard !started else { return }
        try controller.updater.start()
        started = true
        availabilityObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.report(.availabilityChanged(self.controller.updater.canCheckForUpdates))
            }
        }
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    var sessionInProgress: Bool {
        controller.updater.sessionInProgress
    }

    func checkForUpdates() {
        NSApplication.shared.activate()
        controller.updater.checkForUpdates()
    }

    nonisolated static func report(
        forUserChoice choice: SPUUserUpdateChoice,
        stage: SPUUserUpdateStage
    ) -> UpdateReport? {
        switch choice {
        case .skip:
            return .cancelledByUser
        case .dismiss:
            return stage == .installing ? nil : .cancelledByUser
        case .install:
            return nil
        @unknown default:
            return nil
        }
    }

    nonisolated static func report(
        forUpdateCycle updateCheck: SPUUpdateCheck,
        error: NSError?
    ) -> UpdateReport? {
        guard let error else {
            return .updateCycleFinished
        }
        // Ignore scheduled/background failures so transient offline wakes do not
        // overwrite Settings with an error; only surface errors from user-initiated checks.
        switch updateCheck {
        case .updates:
            return UpdateErrorMapping.report(forError: error)
        case .updatesInBackground, .updateInformation:
            return nil
        @unknown default:
            return nil
        }
    }
}

@MainActor
final class SparkleDelegateBridge: NSObject, SPUUpdaterDelegate,
    SPUStandardUserDriverDelegate
{
    private let report: (UpdateReport) -> Void

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
        super.init()
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        _ = update
        _ = immediateFocus
        return false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        _ = state
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        Task { @MainActor [weak self] in
            self?.report(.foundUpdate(version: version))
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        report(.foundUpdate(version: item.displayVersionString))
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if let updateReport = SparkleUpdaterService.report(
            forUserChoice: choice,
            stage: state.stage
        ) {
            report(updateReport)
        }
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        _ = updater
        report(.cancelledByUser)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        report(.noUpdateFound)
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        if let updateReport = SparkleUpdaterService.report(
            forUpdateCycle: updateCheck,
            error: error as NSError?
        ) {
            report(updateReport)
        }
    }
}
