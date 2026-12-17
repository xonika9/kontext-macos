import Darwin
import Foundation

public enum IPCTokenStoreError: Error, Equatable, Sendable {
    case writeFailed(String)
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
    public func readToken() -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let raw = String(data: data, encoding: .utf8) else {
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

        guard fileManager.createFile(
            atPath: tempURL.path,
            contents: Data(token.utf8),
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw IPCTokenStoreError.writeFailed(tempURL.path)
        }

        do {
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            if rename(tempURL.path, fileURL.path) != 0 {
                throw IPCTokenStoreError.atomicReplaceFailed(errno)
            }
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }

        return token
    }
}
