import Darwin
import Foundation

public enum KontextConstants {
    public static let appBundleIdentifier = "dev.gotacat.Kontext"
    public static let extensionBundleIdentifier = "dev.gotacat.Kontext.FinderSync"
    public static let urlScheme = "kontext"
    public static let urlHost = "run"
    public static let vsCodeBundleIdentifier = "com.microsoft.VSCode"
    public static let vsCodeFallbackApplicationPath = "/Applications/Visual Studio Code.app"
    public static let dataDirectoryEnvironmentKey = "KONTEXT_DATA_DIR"

    public static let configChangedNotification = Notification.Name("dev.gotacat.Kontext.configDidChange")
    public static let forwardedURLNotification = Notification.Name("dev.gotacat.Kontext.forwardedURL")

    /// Resolves the real user home directory even inside a sandboxed `.appex`,
    /// where `FileManager.default.homeDirectoryForCurrentUser` points at the sandbox container.
    /// Fails closed to `/var/empty` when the user record is unavailable.
    public static func realHomeDirectoryURL() -> URL {
        if let passwd = getpwuid(getuid()), let directory = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return URL(fileURLWithPath: "/var/empty", isDirectory: true)
    }

    public static func supportDirectoryURL() -> URL {
        realHomeDirectoryURL()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Kontext", isDirectory: true)
    }

    /// Validates a `KONTEXT_DATA_DIR` override: it must be an absolute, non-root, NUL-free path.
    public static func validatedOverrideDirectoryURL(from rawValue: String?) -> URL? {
        guard let rawValue, !rawValue.isEmpty, rawValue.hasPrefix("/") else {
            return nil
        }
        guard !rawValue.unicodeScalars.contains("\0") else {
            return nil
        }
        let standardized = URL(fileURLWithPath: rawValue, isDirectory: true).standardizedFileURL
        guard standardized.path != "/", standardized.path.hasPrefix("/") else {
            return nil
        }
        return standardized
    }

    /// Resolves the host app's support directory, honoring a validated `KONTEXT_DATA_DIR`
    /// override for isolated runs while leaving `supportDirectoryURL()` anchored to the
    /// real user home for the sandboxed Finder extension.
    public static func hostSupportDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = validatedOverrideDirectoryURL(from: environment[dataDirectoryEnvironmentKey]) {
            return override
        }
        return supportDirectoryURL()
    }

    public static func configFileURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("config.json", isDirectory: false)
    }

    public static func ipcTokenFileURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("ipc.token", isDirectory: false)
    }

    public static func templatesDirectoryURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("Templates", isDirectory: true)
    }

    public static func pendingURLsDirectoryURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("pending-urls", isDirectory: true)
    }
}
