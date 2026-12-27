import Darwin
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

    public static func directoryStamp(for directory: URL) -> TemplateDirectoryStamp? {
        var info = stat()
        guard stat(directory.path, &info) == 0 else {
            let code = errno
            return code == ENOENT || code == ENOTDIR ? .missing : nil
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            return .missing
        }
        let modificationTime = TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return .present(
            modificationDate: Date(timeIntervalSince1970: modificationTime),
            inode: UInt64(info.st_ino)
        )
    }
}
