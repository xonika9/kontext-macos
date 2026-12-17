import Foundation
import KontextCore

/// Turns an update-mechanism error code into a report the settings screen can
/// show. Messages are fixed strings: raw error details never reach this path.
enum UpdateErrorMapping {
    // Codes come from Sparkle's `SUError` enumeration. They are spelled out
    // here so the mapping can be tested on its own.
    static let sparkleErrorDomain = "SUSparkleErrorDomain"
    static let noUpdateCode = 1001
    static let installationCanceledCode = 4007
    static let installationAuthorizeLaterCode = 4008
    static let runningFromDiskImageCode = 1003
    static let runningTranslocatedCode = 1005
    static let insecureFeedURLCode = 3

    static func report(forError error: NSError) -> UpdateReport {
        report(forErrorCode: error.code, domain: error.domain)
    }

    static func report(forErrorCode code: Int, domain: String) -> UpdateReport {
        guard domain == sparkleErrorDomain else {
            return .failed(message: localized("update.error.generic", fallback: "Couldn't check for updates. Try again later."))
        }

        switch code {
        case noUpdateCode:
            return .noUpdateFound

        case installationCanceledCode, installationAuthorizeLaterCode:
            return .cancelledByUser

        case runningFromDiskImageCode:
            return .failed(message: localized(
                "update.error.diskImage",
                fallback: "Copy the app to Applications — updates can't be installed from a disk image."
            ))

        case runningTranslocatedCode:
            return .failed(message: localized(
                "update.error.translocated",
                fallback: "Copy the app to Applications and launch it from there, otherwise updates can't be installed."
            ))

        case insecureFeedURLCode:
            return .failed(message: localized(
                "update.error.insecureFeed",
                fallback: "The update feed URL must use HTTPS."
            ))

        case 1000, 1002, 1004:
            return .failed(message: localized(
                "update.error.readData",
                fallback: "Couldn't read the update information."
            ))

        case 2000, 2001:
            return .failed(message: localized(
                "update.error.download",
                fallback: "Couldn't download the update. Check your connection."
            ))

        case 3000...3999:
            return .failed(message: localized(
                "update.error.authenticity",
                fallback: "Couldn't verify the update's authenticity."
            ))

        case 4000...4999:
            return .failed(message: localized(
                "update.error.install",
                fallback: "Couldn't install the update."
            ))

        default:
            return .failed(message: localized("update.error.generic", fallback: "Couldn't check for updates. Try again later."))
        }
    }

    private static func localized(_ key: String, fallback: String) -> String {
        KontextLocalization.localized(key, bundle: .main, value: fallback)
    }
}
