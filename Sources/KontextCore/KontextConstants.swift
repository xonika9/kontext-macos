import Darwin
import Foundation

public enum KontextPrivateDirectoryError: Error, Equatable, Sendable {
    case creationFailed(Int32)
    case invalidDirectory
}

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
    public static func realHomeDirectoryURL() -> URL {
        if let passwd = getpwuid(getuid()), let directory = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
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

    /// Creates (if missing) and opens only the leaf directory with `0o700` permissions,
    /// validating via `O_NOFOLLOW` + `fstat` that it is a real directory owned by `getuid()`.
    /// Intermediate parent directories are created with default permissions and never chmodded.
    public static func openOrCreatePrivateDirectory(
        at directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> Int32 {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        guard !path.isEmpty, path != "/" else {
            throw KontextPrivateDirectoryError.invalidDirectory
        }

        if mkdir(path, 0o700) != 0 {
            let createError = errno
            if createError == ENOENT {
                let parentURL = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
                do {
                    try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
                } catch {
                    let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
                    let code = cause?.domain == NSPOSIXErrorDomain ? Int32(exactly: cause?.code ?? 0) : nil
                    throw KontextPrivateDirectoryError.creationFailed(code ?? EIO)
                }
                if mkdir(path, 0o700) != 0 {
                    let retryError = errno
                    if retryError != EEXIST {
                        throw KontextPrivateDirectoryError.creationFailed(retryError)
                    }
                }
            } else if createError != EEXIST {
                throw KontextPrivateDirectoryError.creationFailed(createError)
            }
        }

        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw KontextPrivateDirectoryError.invalidDirectory
        }

        var directoryStat = stat()
        guard fstat(descriptor, &directoryStat) == 0,
              (directoryStat.st_mode & S_IFMT) == S_IFDIR,
              directoryStat.st_uid == getuid() else {
            close(descriptor)
            throw KontextPrivateDirectoryError.invalidDirectory
        }

        if (directoryStat.st_mode & 0o777) != 0o700 {
            guard fchmod(descriptor, 0o700) == 0 else {
                let chmodError = errno
                close(descriptor)
                throw KontextPrivateDirectoryError.creationFailed(chmodError)
            }
        }

        return descriptor
    }

    public static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        guard !data.isEmpty else {
            return true
        }
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                errno = EINVAL
                return false
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    if written == 0 {
                        errno = EIO
                    }
                    return false
                }
            }
            return true
        }
    }
}
