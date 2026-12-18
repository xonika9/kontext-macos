import Darwin
import Foundation

public struct KontextConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var actions: [ActionEntry]

    public static let `default` = KontextConfig(
        schemaVersion: currentSchemaVersion,
        actions: KontextAction.defaultDescriptors.map { descriptor in
            ActionEntry(id: descriptor.id, isEnabled: descriptor.defaultEnabled)
        }
    )

    public init(schemaVersion: Int = KontextConfig.currentSchemaVersion, actions: [ActionEntry]) {
        self.schemaVersion = schemaVersion
        self.actions = actions
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case actions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decode(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        let rawEntries = (try? container.decode([RawActionEntry].self, forKey: .actions)) ?? []
        self.actions = Self.normalizedActions(from: rawEntries)
    }

    private static func normalizedActions(from rawEntries: [RawActionEntry]) -> [ActionEntry] {
        var result: [ActionEntry] = []
        var seen: Set<ActionID> = []

        for rawEntry in rawEntries {
            guard let idString = rawEntry.id,
                  let id = ActionID(rawValue: idString),
                  let descriptor = KontextAction.descriptor(for: id),
                  !seen.contains(id) else {
                continue
            }
            result.append(ActionEntry(id: id, isEnabled: rawEntry.isEnabled ?? descriptor.defaultEnabled))
            seen.insert(id)
        }

        for descriptor in KontextAction.defaultDescriptors where !seen.contains(descriptor.id) {
            result.append(ActionEntry(id: descriptor.id, isEnabled: descriptor.defaultEnabled))
        }

        return result
    }
}

public struct ActionEntry: Codable, Equatable, Sendable {
    public var id: ActionID
    public var isEnabled: Bool

    public init(id: ActionID, isEnabled: Bool) {
        self.id = id
        self.isEnabled = isEnabled
    }
}

private struct RawActionEntry: Decodable {
    let id: String?
    let isEnabled: Bool?

    private enum CodingKeys: String, CodingKey {
        case id
        case isEnabled
    }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.id = nil
            self.isEnabled = nil
            return
        }
        self.id = try? container.decode(String.self, forKey: .id)
        self.isEnabled = try? container.decode(Bool.self, forKey: .isEnabled)
    }
}

public enum KontextConfigStoreError: Error, Equatable, Sendable {
    case openFailed(Int32)
    case statFailed(Int32)
    case nonRegularFile
    case fileTooLarge
    case readFailed(Int32)
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
}

public final class KontextConfigStore: @unchecked Sendable {
    public static let maxConfigBytes = 64 * 1024

    private struct FileStamp: Equatable {
        let modificationSeconds: Int
        let modificationNanoseconds: Int
        let size: UInt64
        let inode: UInt64

        init(stat fileStat: stat) {
            self.modificationSeconds = fileStat.st_mtimespec.tv_sec
            self.modificationNanoseconds = fileStat.st_mtimespec.tv_nsec
            self.size = UInt64(fileStat.st_size)
            self.inode = UInt64(fileStat.st_ino)
        }
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let maxConfigBytes: Int
    private let onAfterRenameForTesting: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var cachedConfig: KontextConfig?
    private var cachedStamp: FileStamp?

    public convenience init(fileURL: URL = KontextConstants.configFileURL(), fileManager: FileManager = .default) {
        self.init(
            fileURL: fileURL,
            fileManager: fileManager,
            maxConfigBytes: Self.maxConfigBytes,
            onAfterRenameForTesting: nil
        )
    }

    internal init(
        fileURL: URL,
        fileManager: FileManager = .default,
        maxConfigBytes: Int = KontextConfigStore.maxConfigBytes,
        onAfterRenameForTesting: (@Sendable () -> Void)? = nil
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.maxConfigBytes = maxConfigBytes
        self.onAfterRenameForTesting = onAfterRenameForTesting
    }

    /// Unconditionally reads and decodes the config file from a pinned regular-file descriptor.
    /// Throws on missing, non-regular, symlinked, oversized, or malformed files.
    public func load() throws -> KontextConfig {
        let (descriptor, _) = try openAndValidateForReading()
        defer {
            close(descriptor)
        }
        let data = try Self.readBounded(from: descriptor, maxBytes: maxConfigBytes)
        return try JSONDecoder().decode(KontextConfig.self, from: data)
    }

    /// Loads the config, reusing the cache when `(mtime, size, inode)` is unchanged.
    /// Transient read/parse failures retain the last valid cached config; a cold failure returns `.default`.
    public func loadCached() -> KontextConfig {
        lock.withLock {
            do {
                let (descriptor, currentStamp) = try openAndValidateForReading()
                defer {
                    close(descriptor)
                }

                if let cachedConfig, cachedStamp == currentStamp {
                    return cachedConfig
                }

                let data = try Self.readBounded(from: descriptor, maxBytes: maxConfigBytes)
                let decoded = try JSONDecoder().decode(KontextConfig.self, from: data)
                cachedConfig = decoded
                cachedStamp = currentStamp
                return decoded
            } catch {
                return cachedConfig ?? .default
            }
        }
    }

    /// Clears the cached file metadata stamp while keeping the last valid
    /// config, so the next read re-checks the file and still falls back to
    /// that config if the file is temporarily unreadable or malformed.
    public func invalidateCacheStamp() {
        lock.withLock {
            cachedStamp = nil
        }
    }

    /// Writes the config atomically via a temp file in the same directory and a POSIX rename.
    public func save(_ config: KontextConfig) throws {
        try lock.withLock {
            let directory = fileURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)

            let tempURL = directory.appendingPathComponent(
                ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
                isDirectory: false
            )
            let descriptor = open(
                tempURL.path,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                0o644
            )
            guard descriptor >= 0 else {
                throw KontextConfigStoreError.writeFailed(errno)
            }

            var descriptorOpen = true
            var shouldRemoveTemp = true
            defer {
                if descriptorOpen {
                    close(descriptor)
                }
                if shouldRemoveTemp {
                    unlink(tempURL.path)
                }
            }

            try Self.writeAll(data, to: descriptor)
            var fileStat = stat()
            guard fstat(descriptor, &fileStat) == 0 else {
                throw KontextConfigStoreError.statFailed(errno)
            }
            guard fileStat.st_size >= 0 else {
                throw KontextConfigStoreError.statFailed(EIO)
            }
            let writtenStamp = FileStamp(stat: fileStat)

            descriptorOpen = false
            if close(descriptor) != 0 {
                throw KontextConfigStoreError.writeFailed(errno)
            }

            if rename(tempURL.path, fileURL.path) != 0 {
                throw KontextConfigStoreError.atomicReplaceFailed(errno)
            }
            shouldRemoveTemp = false
            onAfterRenameForTesting?()

            cachedConfig = config
            cachedStamp = writtenStamp
        }
    }

    private func openAndValidateForReading() throws -> (descriptor: Int32, stamp: FileStamp) {
        let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw KontextConfigStoreError.openFailed(errno)
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0 else {
            let errorNumber = errno
            close(descriptor)
            throw KontextConfigStoreError.statFailed(errorNumber)
        }

        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            throw KontextConfigStoreError.nonRegularFile
        }

        guard fileStat.st_size >= 0, fileStat.st_size <= Int64(maxConfigBytes) else {
            close(descriptor)
            throw KontextConfigStoreError.fileTooLarge
        }

        return (descriptor, FileStamp(stat: fileStat))
    }

    internal static func readBounded(from descriptor: Int32, maxBytes: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let remaining = (maxBytes + 1) - data.count
            if remaining <= 0 {
                throw KontextConfigStoreError.fileTooLarge
            }
            let toRead = min(buffer.count, remaining)
            let bytesRead = read(descriptor, &buffer, toRead)
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0..<bytesRead])
                if data.count > maxBytes {
                    throw KontextConfigStoreError.fileTooLarge
                }
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw KontextConfigStoreError.readFailed(errno)
            }
        }
        return data
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard !rawBuffer.isEmpty else {
                return
            }
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw KontextConfigStoreError.writeFailed(EINVAL)
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    throw KontextConfigStoreError.writeFailed(errno)
                }
            }
        }
    }
}
