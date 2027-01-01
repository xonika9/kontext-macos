import Darwin
import Foundation

public struct KontextConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var actions: [ActionEntry]

    public var hasUnsupportedNewerSchemaVersion: Bool {
        schemaVersion > Self.currentSchemaVersion
    }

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
        let rawEntries = try container.decode([RawActionEntry].self, forKey: .actions)
        let decodedEntries: [ActionEntry] = rawEntries.compactMap { rawEntry in
            guard let idString = rawEntry.id,
                  let id = ActionID(rawValue: idString),
                  let descriptor = KontextAction.descriptor(for: id) else {
                return nil
            }
            return ActionEntry(id: id, isEnabled: rawEntry.isEnabled ?? descriptor.defaultEnabled)
        }
        self.actions = Self.normalizedActions(from: decodedEntries)
    }

    public func normalized() -> KontextConfig {
        KontextConfig(
            schemaVersion: schemaVersion,
            actions: Self.normalizedActions(from: actions)
        )
    }

    private static func normalizedActions(from entries: [ActionEntry]) -> [ActionEntry] {
        var result: [ActionEntry] = []
        var seen: Set<ActionID> = []

        for entry in entries {
            guard !seen.contains(entry.id) else {
                continue
            }
            result.append(entry)
            seen.insert(entry.id)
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
    case unexpectedOwner
    case fileTooLarge
    case readFailed(Int32)
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
    case unsupportedNewerSchemaVersion(found: Int, supported: Int)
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

    private struct SchemaVersionProbe: Decodable {
        let schemaVersion: Int?
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let expectedOwnerUID: uid_t
    private let tempNameGenerator: @Sendable () -> String
    private let onAfterRenameForTesting: (@Sendable () -> Void)?
    private let replaceFile: @Sendable (Int32, String, String) -> Int32
    private let lock = NSLock()
    private var cachedConfig: KontextConfig?
    private var cachedStamp: FileStamp?

    public convenience init(fileURL: URL = KontextConstants.configFileURL(), fileManager: FileManager = .default) {
        self.init(
            fileURL: fileURL,
            fileManager: fileManager,
            onAfterRenameForTesting: nil
        )
    }

    internal init(
        fileURL: URL,
        fileManager: FileManager = .default,
        expectedOwnerUID: uid_t = getuid(),
        replaceFile: @escaping @Sendable (Int32, String, String) -> Int32 = { directory, source, destination in
            renameat(directory, source, directory, destination) == 0 ? 0 : errno
        },
        tempNameGenerator: @escaping @Sendable () -> String = { UUID().uuidString },
        onAfterRenameForTesting: (@Sendable () -> Void)? = nil
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.expectedOwnerUID = expectedOwnerUID
        self.replaceFile = replaceFile
        self.tempNameGenerator = tempNameGenerator
        self.onAfterRenameForTesting = onAfterRenameForTesting
    }

    /// Unconditionally reads and decodes the config file from a pinned regular-file descriptor.
    /// Throws on missing, non-regular, symlinked, foreign-owned, oversized, or malformed files.
    public func load() throws -> KontextConfig {
        let (descriptor, _) = try openAndValidateForReading()
        defer {
            close(descriptor)
        }
        let data = try Self.readBounded(from: descriptor, maxBytes: Self.maxConfigBytes)
        return try JSONDecoder().decode(KontextConfig.self, from: data)
    }

    /// Loads the config, reusing the cache when `(mtime, size, inode)` is unchanged.
    /// Deleting the config file clears the cache and returns `.default`; other read/parse
    /// failures retain the last valid cached config, and a cold failure returns `.default`.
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

                let data = try Self.readBounded(from: descriptor, maxBytes: Self.maxConfigBytes)
                let decoded = try JSONDecoder().decode(KontextConfig.self, from: data)
                cachedConfig = decoded
                cachedStamp = currentStamp
                return decoded
            } catch KontextConfigStoreError.openFailed(ENOENT) {
                cachedConfig = nil
                cachedStamp = nil
                return .default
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

    /// Writes the config atomically via an exclusive `0o600` temp file in the validated directory and a POSIX rename.
    public func save(_ config: KontextConfig) throws {
        try lock.withLock {
            let normalizedConfig = config.normalized()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(normalizedConfig)

            let directory = fileURL.deletingLastPathComponent()
            let dirDescriptor = try KontextConstants.openOrCreatePrivateDirectory(
                at: directory,
                fileManager: fileManager
            )
            defer { close(dirDescriptor) }

            let fileName = fileURL.lastPathComponent
            let supported = KontextConfig.currentSchemaVersion
            do {
                let (fd, _) = try openAndValidateForReading(in: dirDescriptor)
                defer { close(fd) }
                let bytes = try Self.readBounded(from: fd, maxBytes: Self.maxConfigBytes)
                if let version = try? JSONDecoder().decode(SchemaVersionProbe.self, from: bytes).schemaVersion,
                   version > supported {
                    throw KontextConfigStoreError.unsupportedNewerSchemaVersion(found: version, supported: supported)
                }
            } catch KontextConfigStoreError.openFailed(ENOENT) {}
            if config.hasUnsupportedNewerSchemaVersion {
                throw KontextConfigStoreError.unsupportedNewerSchemaVersion(found: config.schemaVersion, supported: supported)
            }
            let tempName = ".\(fileName).\(tempNameGenerator()).tmp"
            let writtenStat: stat
            do {
                writtenStat = try KontextConstants.writePrivateFile(
                    in: dirDescriptor,
                    tempName: tempName,
                    finalName: fileName,
                    data: data,
                    replace: replaceFile
                )
            } catch let error as KontextPrivateFileError {
                switch error {
                case .statFailed(let code):
                    throw KontextConfigStoreError.statFailed(code)
                case .replaceFailed(let code):
                    throw KontextConfigStoreError.atomicReplaceFailed(code)
                case .writeFailed(let code):
                    throw KontextConfigStoreError.writeFailed(code)
                }
            }
            let writtenStamp = FileStamp(stat: writtenStat)

            onAfterRenameForTesting?()
            cachedConfig = normalizedConfig
            cachedStamp = writtenStamp
        }
    }

    private func openAndValidateForReading(in directory: Int32? = nil) throws -> (descriptor: Int32, stamp: FileStamp) {
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let descriptor = directory.map { openat($0, fileURL.lastPathComponent, flags) } ?? open(fileURL.path, flags)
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

        guard fileStat.st_uid == expectedOwnerUID else {
            close(descriptor)
            throw KontextConfigStoreError.unexpectedOwner
        }

        guard fileStat.st_size >= 0, fileStat.st_size <= Int64(Self.maxConfigBytes) else {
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
}
