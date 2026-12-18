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
    case atomicReplaceFailed(Int32)
    case unsupportedNewerSchemaVersion(found: Int, supported: Int)
}

public final class KontextConfigStore: @unchecked Sendable {
    private struct FileStamp: Equatable {
        let modificationDate: Date?
        let size: UInt64
        let inode: UInt64
    }

    private struct SchemaVersionProbe: Decodable {
        let schemaVersion: Int?
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let replaceFile: @Sendable (String, String) -> Int32
    private let lock = NSLock()
    private var cachedConfig: KontextConfig?
    private var cachedStamp: FileStamp?

    public init(fileURL: URL = KontextConstants.configFileURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.replaceFile = { sourcePath, destinationPath in
            rename(sourcePath, destinationPath) == 0 ? 0 : errno
        }
    }

    init(
        fileURL: URL = KontextConstants.configFileURL(),
        fileManager: FileManager = .default,
        replaceFile: @escaping @Sendable (String, String) -> Int32
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.replaceFile = replaceFile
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

    /// Writes the config atomically via a temp file in the same directory and a POSIX rename.
    public func save(_ config: KontextConfig) throws {
        try lock.withLock {
            if let foundVersion = onDiskUnsupportedSchemaVersion() {
                throw KontextConfigStoreError.unsupportedNewerSchemaVersion(
                    found: foundVersion,
                    supported: KontextConfig.currentSchemaVersion
                )
            }
            if config.hasUnsupportedNewerSchemaVersion {
                throw KontextConfigStoreError.unsupportedNewerSchemaVersion(
                    found: config.schemaVersion,
                    supported: KontextConfig.currentSchemaVersion
                )
            }

            let directory = fileURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)

            let tempURL = directory.appendingPathComponent(
                ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
                isDirectory: false
            )
            do {
                try data.write(to: tempURL, options: [])
                let replaceError = replaceFile(tempURL.path, fileURL.path)
                if replaceError != 0 {
                    throw KontextConfigStoreError.atomicReplaceFailed(replaceError)
                }
            } catch {
                try? fileManager.removeItem(at: tempURL)
                throw error
            }

            cachedConfig = config
            cachedStamp = fileStamp()
        }
    }

    private func onDiskUnsupportedSchemaVersion() -> Int? {
        guard let data = try? Data(contentsOf: fileURL),
              let probe = try? JSONDecoder().decode(SchemaVersionProbe.self, from: data),
              let schemaVersion = probe.schemaVersion,
              schemaVersion > KontextConfig.currentSchemaVersion else {
            return nil
        }
        return schemaVersion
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
