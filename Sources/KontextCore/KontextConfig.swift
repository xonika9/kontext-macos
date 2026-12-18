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
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
}

public final class KontextConfigStore: @unchecked Sendable {
    private struct FileStamp: Equatable {
        let modificationDate: Date?
        let size: UInt64
        let inode: UInt64
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let tempNameGenerator: @Sendable () -> String
    private let lock = NSLock()
    private var cachedConfig: KontextConfig?
    private var cachedStamp: FileStamp?

    public init(fileURL: URL = KontextConstants.configFileURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.tempNameGenerator = { UUID().uuidString }
    }

    init(
        fileURL: URL = KontextConstants.configFileURL(),
        fileManager: FileManager = .default,
        tempNameGenerator: @escaping @Sendable () -> String
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.tempNameGenerator = tempNameGenerator
    }

    /// Unconditionally reads and decodes the config file. Throws on missing or malformed files.
    public func load() throws -> KontextConfig {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(KontextConfig.self, from: data)
    }

    /// Loads the config, reusing the cache when `(mtime, size, inode)` is unchanged.
    /// Transient read/parse failures retain the last valid cached config; a cold failure returns `.default`.
    public func loadCached() -> KontextConfig {
        lock.withLock {
            guard let currentStamp = fileStamp() else {
                return cachedConfig ?? .default
            }
            if let cachedConfig, cachedStamp == currentStamp {
                return cachedConfig
            }

            do {
                let data = try Data(contentsOf: fileURL)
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
            let tempName = ".\(fileName).\(tempNameGenerator()).tmp"
            let fileDescriptor = openat(
                dirDescriptor,
                tempName,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                0o600
            )
            guard fileDescriptor >= 0 else {
                throw KontextConfigStoreError.writeFailed(errno)
            }

            var shouldRemoveTemp = true
            defer {
                if shouldRemoveTemp {
                    unlinkat(dirDescriptor, tempName, 0)
                }
            }

            var writeError: Int32?
            if fchmod(fileDescriptor, 0o600) != 0 {
                writeError = errno
            } else if !KontextConstants.writeAll(data, to: fileDescriptor) {
                writeError = errno
            }
            if close(fileDescriptor) != 0, writeError == nil {
                writeError = errno
            }
            if let writeError {
                throw KontextConfigStoreError.writeFailed(writeError)
            }

            if renameat(dirDescriptor, tempName, dirDescriptor, fileName) != 0 {
                throw KontextConfigStoreError.atomicReplaceFailed(errno)
            }
            shouldRemoveTemp = false

            cachedConfig = config
            cachedStamp = fileStamp()
        }
    }

    private func fileStamp() -> FileStamp? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path) else {
            return nil
        }
        let modificationDate = attributes[.modificationDate] as? Date
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileStamp(modificationDate: modificationDate, size: size, inode: inode)
    }
}
