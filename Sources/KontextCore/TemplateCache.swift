import Foundation

public enum TemplateDirectoryStamp: Equatable, Sendable {
    case missing
    case present(modificationDate: Date?, inode: UInt64)
}

public final class TemplateCache: @unchecked Sendable {
    public typealias StampProvider = @Sendable (URL) -> TemplateDirectoryStamp?
    public typealias Loader = @Sendable (URL) -> TemplateLoadResult

    private let templatesDirectoryURL: URL
    private let stampProvider: StampProvider
    private let loader: Loader
    private let lock = NSLock()

    private var generation: UInt64 = 0
    private var cachedStamp: TemplateDirectoryStamp?
    private var cachedTemplates: [FileTemplate] = []

    public init(
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(),
        stampProvider: @escaping StampProvider = { TemplateCache.directoryStamp(for: $0) },
        loader: @escaping Loader = { FileTemplateCatalog.loadTemplatesResult(templatesDirectory: $0) }
    ) {
        self.templatesDirectoryURL = templatesDirectoryURL
        self.stampProvider = stampProvider
        self.loader = loader
    }

    public func loadTemplates() -> [FileTemplate] {
        // Capture generation before reading disk metadata or enumerating so any
        // concurrent invalidation or newer commit prevents a stale overwrite.
        let startGeneration = lock.withLock { generation }

        let stamp = stampProvider(templatesDirectoryURL)

        if let stamp, let cached = lock.withLock({
            cachedStamp == stamp ? cachedTemplates : nil
        }) {
            return cached
        }

        let result = loader(templatesDirectoryURL)

        if result.isComplete, let stamp {
            lock.withLock {
                guard generation == startGeneration else {
                    return
                }
                cachedStamp = stamp
                cachedTemplates = result.templates
                generation &+= 1
            }
        }

        return result.templates
    }

    public func invalidate() {
        lock.withLock {
            generation &+= 1
            cachedStamp = nil
            cachedTemplates = []
        }
    }

    public static func directoryStamp(
        for directory: URL,
        fileManager: FileManager = .default
    ) -> TemplateDirectoryStamp? {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: directory.path)
            let modificationDate = attributes[.modificationDate] as? Date
            let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            return .present(modificationDate: modificationDate, inode: inode)
        } catch {
            if FileTemplateCatalog.isMissingDirectoryError(error) {
                return .missing
            }
            return nil
        }
    }
}
