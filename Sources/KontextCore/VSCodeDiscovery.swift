import AppKit
import Darwin
import Foundation

public struct VSCodeBundleStamp: Equatable, Sendable {
    public struct InfoPlistStamp: Equatable, Sendable {
        public let device: Int32
        public let inode: UInt64
        public let size: Int64
        public let mode: UInt16
        public let modificationSeconds: Int
        public let modificationNanoseconds: Int

        init(stat fileStat: stat) {
            self.device = Int32(fileStat.st_dev)
            self.inode = UInt64(fileStat.st_ino)
            self.size = Int64(fileStat.st_size)
            self.mode = UInt16(fileStat.st_mode)
            self.modificationSeconds = fileStat.st_mtimespec.tv_sec
            self.modificationNanoseconds = fileStat.st_mtimespec.tv_nsec
        }
    }

    public enum InfoPlistState: Equatable, Sendable {
        case regularFile(InfoPlistStamp)
        case unreadable
    }

    public let bundleDevice: Int32
    public let bundleInode: UInt64
    public let infoPlist: InfoPlistState
}

public struct VSCodeDiscovery: Sendable {
    public typealias LaunchServicesLookup = @Sendable (String) -> URL?

    public static let defaultFallbackApplicationURL = URL(
        fileURLWithPath: KontextConstants.vsCodeFallbackApplicationPath,
        isDirectory: true
    )

    private let bundleIdentifier: String
    private let fallbackApplicationURL: URL
    private let launchServicesLookup: LaunchServicesLookup

    public init(
        bundleIdentifier: String = KontextConstants.vsCodeBundleIdentifier,
        fallbackApplicationURL: URL = defaultFallbackApplicationURL,
        launchServicesLookup: @escaping LaunchServicesLookup = Self.defaultLaunchServicesLookup
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.fallbackApplicationURL = fallbackApplicationURL
        self.launchServicesLookup = launchServicesLookup
    }

    public func locateApplication() -> URL? {
        locateApplicationWithStamp()?.url
    }

    internal func locateApplicationWithStamp() -> (url: URL, stamp: VSCodeBundleStamp?)? {
        if let candidate = launchServicesLookup(bundleIdentifier) {
            let validation = Self.validateBundle(at: candidate, expectedBundleIdentifier: bundleIdentifier)
            if validation.isValid {
                return (candidate, validation.stamp)
            }
            if candidate.standardizedFileURL == fallbackApplicationURL.standardizedFileURL {
                return nil
            }
        }
        let fallbackValidation = Self.validateBundle(
            at: fallbackApplicationURL,
            expectedBundleIdentifier: bundleIdentifier
        )
        if fallbackValidation.isValid {
            return (fallbackApplicationURL, fallbackValidation.stamp)
        }
        return nil
    }

    public static func defaultLaunchServicesLookup(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    public static func bundleStamp(for url: URL) -> VSCodeBundleStamp? {
        guard url.isFileURL else {
            return nil
        }

        var bundleStat = stat()
        guard stat(url.path, &bundleStat) == 0,
              (bundleStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let infoPlistURL = url
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        guard let infoPlist = infoPlistState(at: infoPlistURL) else {
            return nil
        }

        return VSCodeBundleStamp(
            bundleDevice: Int32(bundleStat.st_dev),
            bundleInode: UInt64(bundleStat.st_ino),
            infoPlist: infoPlist
        )
    }

    private static let maximumInfoPlistByteCount = 1024 * 1024

    public static func defaultValidateBundle(
        at url: URL,
        expectedBundleIdentifier: String
    ) -> Bool {
        validateBundle(at: url, expectedBundleIdentifier: expectedBundleIdentifier).isValid
    }

    private static func validateBundle(
        at url: URL,
        expectedBundleIdentifier: String
    ) -> (isValid: Bool, stamp: VSCodeBundleStamp?) {
        guard url.isFileURL else {
            return (false, nil)
        }

        var st = stat()
        guard stat(url.path, &st) == 0 else {
            return (errno == EPERM || errno == EACCES, nil)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return (false, nil) }

        let infoPlistURL = url
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)

        let descriptor = infoPlistURL.path.withCString { path in
            while true {
                let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if fd >= 0 || errno != EINTR {
                    return fd
                }
            }
        }
        guard descriptor >= 0 else {
            // In a sandboxed extension, Info.plist inside an existing application bundle
            // may be unreadable due to sandbox permissions; accept only permission errors.
            guard errno == EPERM || errno == EACCES else {
                return (false, nil)
            }
            let stamp = infoPlistState(at: infoPlistURL).map { infoPlist in
                VSCodeBundleStamp(
                    bundleDevice: Int32(st.st_dev),
                    bundleInode: UInt64(st.st_ino),
                    infoPlist: infoPlist
                )
            }
            return (true, stamp)
        }
        defer {
            _ = Darwin.close(descriptor)
        }

        var fileStat = stat()
        guard Darwin.fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_size >= 0,
              fileStat.st_size <= maximumInfoPlistByteCount,
              let data = KontextConstants.readAll(
                  from: descriptor,
                  maxBytes: maximumInfoPlistByteCount
              ) else {
            return (false, nil)
        }

        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            return (false, nil)
        }

        guard bundleID == expectedBundleIdentifier else {
            return (false, nil)
        }

        let stamp = VSCodeBundleStamp(
            bundleDevice: Int32(st.st_dev),
            bundleInode: UInt64(st.st_ino),
            infoPlist: .regularFile(.init(stat: fileStat))
        )
        return (true, stamp)
    }

    private static func infoPlistState(at infoPlistURL: URL) -> VSCodeBundleStamp.InfoPlistState? {
        var plistStat = stat()
        if lstat(infoPlistURL.path, &plistStat) == 0 {
            guard (plistStat.st_mode & S_IFMT) == S_IFREG else {
                return nil
            }
            return .regularFile(.init(stat: plistStat))
        }
        if errno == EPERM || errno == EACCES {
            return .unreadable
        }
        return nil
    }
}

public final class VSCodeDiscoveryCache: @unchecked Sendable {
    private struct CachedApplication: Equatable {
        let url: URL
        let stamp: VSCodeBundleStamp
    }

    private let discovery: VSCodeDiscovery
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var cachedApplication: CachedApplication?

    public init(discovery: VSCodeDiscovery = VSCodeDiscovery()) {
        self.discovery = discovery
    }

    public func locateApplication() -> URL? {
        let snapshot: (entry: CachedApplication?, generation: UInt64) = lock.withLock {
            (cachedApplication, generation)
        }

        if let entry = snapshot.entry {
            if let currentStamp = VSCodeDiscovery.bundleStamp(for: entry.url),
               currentStamp == entry.stamp {
                return entry.url
            }
            lock.withLock {
                if generation == snapshot.generation, cachedApplication == entry {
                    cachedApplication = nil
                }
            }
        }

        guard let resolved = discovery.locateApplicationWithStamp() else {
            lock.withLock {
                if generation == snapshot.generation {
                    cachedApplication = nil
                    generation &+= 1
                }
            }
            return nil
        }

        if let stamp = resolved.stamp {
            lock.withLock {
                guard generation == snapshot.generation else {
                    return
                }
                cachedApplication = CachedApplication(url: resolved.url, stamp: stamp)
                generation &+= 1
            }
        }

        return resolved.url
    }

    public func invalidate() {
        lock.withLock {
            generation &+= 1
            cachedApplication = nil
        }
    }
}
