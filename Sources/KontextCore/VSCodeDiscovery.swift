import AppKit
import Darwin
import Foundation

public struct VSCodeDiscovery: Sendable {
    public typealias LaunchServicesLookup = @Sendable (String) -> URL?
    public typealias BundleValidator = @Sendable (URL, String) -> Bool

    public static let defaultFallbackApplicationURL = URL(
        fileURLWithPath: KontextConstants.vsCodeFallbackApplicationPath,
        isDirectory: true
    )

    private let bundleIdentifier: String
    private let fallbackApplicationURL: URL
    private let launchServicesLookup: LaunchServicesLookup
    private let validateBundle: BundleValidator

    public init(
        bundleIdentifier: String = KontextConstants.vsCodeBundleIdentifier,
        fallbackApplicationURL: URL = defaultFallbackApplicationURL,
        launchServicesLookup: @escaping LaunchServicesLookup = Self.defaultLaunchServicesLookup,
        validateBundle: @escaping BundleValidator = Self.defaultValidateBundle
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.fallbackApplicationURL = fallbackApplicationURL
        self.launchServicesLookup = launchServicesLookup
        self.validateBundle = validateBundle
    }

    public func locateApplication() -> URL? {
        if let candidate = launchServicesLookup(bundleIdentifier) {
            if validateBundle(candidate, bundleIdentifier) {
                return candidate
            }
            if candidate.standardizedFileURL == fallbackApplicationURL.standardizedFileURL {
                return nil
            }
        }
        if validateBundle(fallbackApplicationURL, bundleIdentifier) {
            return fallbackApplicationURL
        }
        return nil
    }

    public static func defaultLaunchServicesLookup(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    public static func defaultValidateBundle(
        at url: URL,
        expectedBundleIdentifier: String
    ) -> Bool {
        defaultValidateBundle(
            at: url,
            expectedBundleIdentifier: expectedBundleIdentifier,
            fileManager: .default
        )
    }

    public static func defaultValidateBundle(
        at url: URL,
        expectedBundleIdentifier: String,
        fileManager: FileManager
    ) -> Bool {
        guard url.isFileURL else {
            return false
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }

        let infoPlistURL = url
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)

        let data: Data
        do {
            data = try Data(contentsOf: infoPlistURL)
        } catch {
            // In a sandboxed extension, Info.plist inside an existing application bundle
            // may be unreadable due to sandbox permissions; accept only permission errors.
            return isPermissionDeniedError(error)
        }

        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            return false
        }

        return bundleID == expectedBundleIdentifier
    }

    private static func isPermissionDeniedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionDeniedError(underlying)
        }
        return false
    }
}
