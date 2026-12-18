import Darwin
import Foundation

public enum IPCTokenStoreError: Error, Equatable, Sendable {
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
}

public struct IPCTokenStore {
    public static let tokenByteCount = 32
    public static let tokenHexLength = 64

    public let fileURL: URL
    public let fileManager: FileManager

    public init(fileURL: URL = KontextConstants.ipcTokenFileURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public static func generateToken() -> String {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: tokenByteCount)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        }

        let hexDigits = Array("0123456789abcdef".utf8)
        var characters: [UInt8] = []
        characters.reserveCapacity(tokenHexLength)
        for byte in bytes {
            characters.append(hexDigits[Int(byte >> 4)])
            characters.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: characters, as: UTF8.self)
    }

    public static func isValidToken(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        guard bytes.count == tokenHexLength else {
            return false
        }
        return bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102) || (byte >= 65 && byte <= 70)
        }
    }

    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = UInt64(left.count ^ right.count)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let leftByte = index < left.count ? UInt64(left[index]) : 0
            let rightByte = index < right.count ? UInt64(right[index]) : 0
            difference |= leftByte ^ rightByte
        }
        return difference == 0
    }

    /// Reads and validates the token without creating or modifying the token file.
    /// Rejects symlinks, non-regular files, foreign-owned files, or files with permissions wider than `0o600`.
    public func readToken() -> String? {
        let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return nil
        }
        defer {
            close(descriptor)
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid(),
              (fileStat.st_mode & 0o777) == 0o600,
              fileStat.st_size > 0,
              fileStat.st_size <= 256 else {
            return nil
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > 256 {
                    return nil
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        guard let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isValidToken(token) ? token : nil
    }

    /// Returns the existing valid token or creates a fresh `0o600` token atomically.
    public func ensureToken() throws -> String {
        if let existing = readToken() {
            return existing
        }

        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let token = Self.generateToken()
        let tempURL = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )

        let descriptor = open(
            tempURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard descriptor >= 0 else {
            throw IPCTokenStoreError.writeFailed(errno)
        }
        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
                unlink(tempURL.path)
            }
        }

        let tokenData = Data(token.utf8)
        guard fchmod(descriptor, 0o600) == 0, Self.writeAll(tokenData, to: descriptor) else {
            let errorCode = errno
            close(descriptor)
            throw IPCTokenStoreError.writeFailed(errorCode)
        }
        close(descriptor)

        if rename(tempURL.path, fileURL.path) != 0 {
            throw IPCTokenStoreError.atomicReplaceFailed(errno)
        }
        shouldRemoveTemp = false

        return token
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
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
                    return false
                }
            }
            return true
        }
    }
}
