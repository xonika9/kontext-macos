import Darwin
import Foundation

public enum KontextConstants {
    public static let appBundleIdentifier = "dev.gotacat.Kontext"
    public static let extensionBundleIdentifier = "dev.gotacat.Kontext.FinderSync"
    public static let urlScheme = "kontext"
    public static let urlHost = "run"
    public static let vsCodeBundleIdentifier = "com.microsoft.VSCode"
    public static let vsCodeFallbackApplicationPath = "/Applications/Visual Studio Code.app"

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

    public static func configFileURL() -> URL {
        supportDirectoryURL().appendingPathComponent("config.json", isDirectory: false)
    }

    public static func ipcTokenFileURL() -> URL {
        supportDirectoryURL().appendingPathComponent("ipc.token", isDirectory: false)
    }

    public static func templatesDirectoryURL() -> URL {
        supportDirectoryURL().appendingPathComponent("Templates", isDirectory: true)
    }

    public static func pendingURLsDirectoryURL() -> URL {
        supportDirectoryURL().appendingPathComponent("pending-urls", isDirectory: true)
    }
}
