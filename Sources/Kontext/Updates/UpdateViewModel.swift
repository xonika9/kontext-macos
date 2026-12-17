import Foundation
import KontextCore
import Observation

@Observable
@MainActor
final class UpdateViewModel {
    private(set) var state: UpdateState = .idle

    /// Version the owner sees, for example `26.12.17.1`.
    let installedVersion: String

    /// Version the update channel compares.
    let canonicalVersion: String

    private(set) var isAvailable = false
    private var mechanismCanCheck = false

    @ObservationIgnored
    private weak var checker: (any UpdateChecking)?

    init(
        installedVersion: String = AppMetadata.displayVersion,
        canonicalVersion: String = AppMetadata.canonicalVersion
    ) {
        self.installedVersion = installedVersion
        self.canonicalVersion = canonicalVersion
    }

    /// The update mechanism is attached after the application finishes
    /// launching, so the settings screen can exist before it.
    func attach(_ checker: any UpdateChecking) {
        self.checker = checker
        isAvailable = true
        mechanismCanCheck = checker.canCheckForUpdates
        state = .idle
    }

    func beginPreparing() { state = .preparing }

    func startupFailed() {
        checker = nil
        isAvailable = false
        mechanismCanCheck = false
        state = .failed(Self.localized(
            "update.error.preparation",
            fallback: "Couldn't prepare updates. Restart the app."
        ))
    }

    var canCheck: Bool {
        guard checker != nil, isAvailable else {
            return false
        }
        return state != .checking && state != .preparing && mechanismCanCheck
    }

    var installedVersionDescription: String {
        if installedVersion == canonicalVersion {
            return String(
                format: Self.localized("update.installed.version", fallback: "Version %@ is installed"),
                installedVersion
            )
        }
        return String(
            format: Self.localized(
                "update.installed.versionWithBuild",
                fallback: "Version %@ (%@) is installed"
            ),
            installedVersion,
            canonicalVersion
        )
    }

    func checkForUpdates() {
        guard let checker, canCheck else {
            if checker == nil && state == .idle {
                state = .failed(Self.localized(
                    "update.error.unavailable",
                    fallback: "Updates aren't available in this build."
                ))
            }
            return
        }

        state = .checking
        checker.checkForUpdates()
    }

    func handle(_ report: UpdateReport) {
        switch report {
        case let .availabilityChanged(available):
            mechanismCanCheck = available
        case let .foundUpdate(version):
            state = .available(version: version)
        case .noUpdateFound:
            state = .upToDate
        case .cancelledByUser:
            state = .idle
        case let .failed(message):
            state = .failed(message)
        case .updateCycleFinished:
            if state == .checking {
                state = .idle
            }
        }
    }

    private static func localized(_ key: String, fallback: String) -> String {
        KontextLocalization.localized(key, bundle: .main, value: fallback)
    }
}
