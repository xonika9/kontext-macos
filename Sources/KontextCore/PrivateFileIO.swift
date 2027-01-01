import Darwin
import Foundation

public enum KontextPrivateDirectoryError: Error, Equatable, Sendable {
    case creationFailed(Int32)
    case invalidDirectory
}

public enum KontextPrivateFileError: Error, Equatable, Sendable {
    case writeFailed(Int32)
    case statFailed(Int32)
    case replaceFailed(Int32)

    public var errorNumber: Int32 {
        switch self {
        case let .writeFailed(code), let .statFailed(code), let .replaceFailed(code): code
        }
    }
}

extension KontextConstants {
    /// Creates (if missing) and opens only the leaf directory with `0o700` permissions,
    /// validating via `O_NOFOLLOW` + `fstat` that it is a real directory owned by `getuid()`.
    /// Intermediate parent directories are created with default permissions and never chmodded.
    public static func openOrCreatePrivateDirectory(
        at directoryURL: URL,
        fileManager: FileManager = .default,
        onDirectoryOpened: (@Sendable () -> Void)? = nil
    ) throws -> Int32 {
        let path = EnclosingHost.normalizedPathWithoutTrailingSlashes(directoryURL.standardizedFileURL.path)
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

        onDirectoryOpened?()

        if (directoryStat.st_mode & 0o7777) != 0o700 {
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

    /// Reads `fd` to EOF. Returns `nil` on a read error or when the content exceeds `maxBytes`.
    public static func readAll(from fd: Int32, maxBytes: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > maxBytes {
                    return nil
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    /// Creates an exclusive `0o600` temp file in a pinned directory descriptor, writes
    /// `data`, captures `fstat` before closing, and removes the temp file on failure.
    /// Publishes the temp file to `finalName` when provided.
    public static func writePrivateFile(
        in directoryDescriptor: Int32,
        tempName: String,
        finalName: String? = nil,
        data: Data,
        replace: (Int32, String, String) -> Int32 = { directory, source, destination in
            renameat(directory, source, directory, destination) == 0 ? 0 : errno
        }
    ) throws(KontextPrivateFileError) -> stat {
        let descriptor = openat(
            directoryDescriptor,
            tempName,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else {
            throw .writeFailed(errno)
        }

        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
                unlinkat(directoryDescriptor, tempName, 0)
            }
        }

        guard fchmod(descriptor, 0o600) == 0, writeAll(data, to: descriptor) else {
            let errorCode = errno
            close(descriptor)
            throw .writeFailed(errorCode)
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0 else {
            let errorCode = errno
            close(descriptor)
            throw .statFailed(errorCode)
        }

        guard close(descriptor) == 0 else {
            throw .writeFailed(errno)
        }
        if let finalName {
            let replaceError = replace(directoryDescriptor, tempName, finalName)
            guard replaceError == 0 else {
                throw .replaceFailed(replaceError)
            }
        }
        shouldRemoveTemp = false
        return fileStat
    }
}
