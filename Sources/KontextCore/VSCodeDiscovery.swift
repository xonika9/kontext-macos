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

    private static let maximumInfoPlistByteCount = 1024 * 1024

    public static func defaultValidateBundle(
        at url: URL,
        expectedBundleIdentifier: String
    ) -> Bool {
        guard url.isFileURL else {
            return false
        }

        var st = stat()
        guard stat(url.path, &st) == 0 else {
            return errno == EPERM || errno == EACCES
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }

        let infoPlistURL = url
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)

        let descriptor = infoPlistURL.path.withCString { path in
            while true {
                let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if fd >= 0 || errno != EINTR {
                    return fd
                }
            }
        }
        guard descriptor >= 0 else {
            // In a sandboxed extension, Info.plist inside an existing application bundle
            // may be unreadable due to sandbox permissions; accept only permission errors.
            return errno == EPERM || errno == EACCES
        }
        defer {
            _ = Darwin.close(descriptor)
        }

        var fileStat = stat()
        guard Darwin.fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_size >= 0,
              fileStat.st_size <= maximumInfoPlistByteCount,
              let data = KontextConstants.readAll(
                  from: descriptor,
                  maxBytes: maximumInfoPlistByteCount
              ) else {
            return false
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
}
