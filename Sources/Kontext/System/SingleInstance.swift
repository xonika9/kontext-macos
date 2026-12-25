import CryptoKit
import Darwin
import Foundation
import KontextCore

final class InstanceLock {
    enum Failure: Error, Equatable {
        case unavailableLockFile
    }

    private let url: URL
    private let fileManager: FileManager
    private let expectedOwnerUID: uid_t
    private let flockOperation: @Sendable (Int32, Int32) -> Int32
    private var descriptor: Int32 = -1

    init(
        url: URL,
        fileManager: FileManager = .default,
        expectedOwnerUID: uid_t = getuid(),
        flockOperation: @escaping @Sendable (Int32, Int32) -> Int32 = { descriptor, operation in
            flock(descriptor, operation)
        }
    ) {
        self.url = url
        self.fileManager = fileManager
        self.expectedOwnerUID = expectedOwnerUID
        self.flockOperation = flockOperation
    }

    deinit {
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    var isHeld: Bool {
        descriptor >= 0
    }

    func acquire() throws -> Bool {
        guard descriptor < 0 else {
            return true
        }

        let dirDescriptor: Int32
        do {
            dirDescriptor = try KontextConstants.openOrCreatePrivateDirectory(
                at: url.deletingLastPathComponent(),
                fileManager: fileManager
            )
        } catch {
            throw Failure.unavailableLockFile
        }
        defer { close(dirDescriptor) }

        var opened: Int32
        repeat {
            opened = openat(dirDescriptor,
                url.lastPathComponent,
                O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
                0o600
            )
        } while opened < 0 && errno == EINTR

        guard opened >= 0 else {
            throw Failure.unavailableLockFile
        }

        var fileStat = stat()
        guard fstat(opened, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == expectedOwnerUID else {
            close(opened)
            throw Failure.unavailableLockFile
        }

        if (fileStat.st_mode & 0o7777) != 0o600 {
            guard fchmod(opened, 0o600) == 0 else {
                close(opened)
                throw Failure.unavailableLockFile
            }
        }

        var locked: Int32
        repeat {
            locked = flockOperation(opened, LOCK_EX | LOCK_NB)
        } while locked != 0 && errno == EINTR

        if locked != 0 {
            let error = errno
            close(opened)
            guard error == EWOULDBLOCK else {
                throw Failure.unavailableLockFile
            }
            return false
        }

        descriptor = opened
        return true
    }

    func release() {
        guard descriptor >= 0 else {
            return
        }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

enum InstanceIdentity {
    static let fallbackBundleIdentifier = KontextConstants.appBundleIdentifier

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? fallbackBundleIdentifier
    }

    static func lockURL(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        KontextConstants.hostSupportDirectoryURL(environment: environment)
            .appendingPathComponent("\(bundleIdentifier).instance.lock", isDirectory: false)
    }

    static func activationNotificationName(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Notification.Name {
        scopedNotificationName(
            base: "\(bundleIdentifier).activateRunningInstance",
            environment: environment
        )
    }

    static func forwardedURLNotificationName(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Notification.Name {
        scopedNotificationName(
            base: KontextConstants.forwardedURLNotification.rawValue,
            environment: environment
        )
    }

    private static func scopedNotificationName(
        base: String,
        environment: [String: String]
    ) -> Notification.Name {
        guard let override = KontextConstants.validatedOverrideDirectoryURL(
            from: environment[KontextConstants.dataDirectoryEnvironmentKey]
        ) else {
            return Notification.Name(base)
        }
        let digest = SHA256.hash(data: Data(override.path.utf8))
        let suffix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return Notification.Name("\(base).\(suffix)")
    }
}

protocol InstanceNotificationCenter: AnyObject {
    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol
    func removeObserver(_ observer: Any)
    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    )
}

extension DistributedNotificationCenter: InstanceNotificationCenter {}

final class ForwardedURLQueue: @unchecked Sendable {
    enum QueueError: Error, Equatable {
        case unavailableQueueDirectory
        case urlTooLarge
        case writeFailed
    }

    static let defaultMaxAge: TimeInterval = 15
    static let defaultTempFileGracePeriod: TimeInterval = 60

    private let directoryURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval
    private let tempFileGracePeriod: TimeInterval
    private let now: @Sendable () -> Date
    private let onDirectoryOpened: @Sendable () -> Void
    private let lock = NSLock()

    init(
        directoryURL: URL = KontextConstants.pendingURLsDirectoryURL(
            in: KontextConstants.hostSupportDirectoryURL()
        ),
        fileManager: FileManager = .default,
        maxAge: TimeInterval = ForwardedURLQueue.defaultMaxAge,
        tempFileGracePeriod: TimeInterval = ForwardedURLQueue.defaultTempFileGracePeriod,
        now: @escaping @Sendable () -> Date = Date.init,
        onDirectoryOpened: @escaping @Sendable () -> Void = {}
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.maxAge = maxAge
        self.tempFileGracePeriod = tempFileGracePeriod
        self.now = now
        self.onDirectoryOpened = onDirectoryOpened
    }

    func enqueue(_ url: URL) throws {
        guard ActionURLCodec.isWithinSizeLimit(url) else {
            throw QueueError.urlTooLarge
        }
        try lock.withLock {
            let dirDescriptor = try openPinnedQueueDirectory()
            defer {
                close(dirDescriptor)
            }

            let identifier = UUID().uuidString
            let tempName = ".\(identifier).tmp"
            let finalName = "\(identifier).url"
            let data = Data(url.absoluteString.utf8)

            let descriptor = openat(
                dirDescriptor,
                tempName,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                0o600
            )
            guard descriptor >= 0 else {
                throw QueueError.writeFailed
            }
            var shouldRemoveTemp = true
            defer {
                if shouldRemoveTemp {
                    unlinkat(dirDescriptor, tempName, 0)
                }
            }

            guard fchmod(descriptor, 0o600) == 0, KontextConstants.writeAll(data, to: descriptor) else {
                close(descriptor)
                throw QueueError.writeFailed
            }
            guard close(descriptor) == 0 else {
                throw QueueError.writeFailed
            }

            guard renameat(dirDescriptor, tempName, dirDescriptor, finalName) == 0 else {
                throw QueueError.writeFailed
            }
            shouldRemoveTemp = false
        }
    }

    func drain() -> [URL] {
        lock.withLock {
            let dirDescriptor = open(
                directoryURL.path,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
            guard dirDescriptor >= 0 else {
                return []
            }

            var dirStat = stat()
            guard fstat(dirDescriptor, &dirStat) == 0,
                  (dirStat.st_mode & S_IFMT) == S_IFDIR,
                  dirStat.st_uid == getuid(),
                  (dirStat.st_mode & 0o077) == 0 else {
                close(dirDescriptor)
                return []
            }

            guard let dirStream = fdopendir(dirDescriptor) else {
                close(dirDescriptor)
                return []
            }
            defer {
                closedir(dirStream)
            }

            let streamFD = dirfd(dirStream)
            guard streamFD >= 0 else {
                return []
            }

            let currentDate = now()
            var candidates: [(name: String, birthTimestamp: TimeInterval)] = []
            var staleTempNames: [String] = []
            while let entryPointer = readdir(dirStream) {
                let name = withUnsafePointer(to: entryPointer.pointee.d_name) { namePointer in
                    namePointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                let isQueueFile = Self.isQueueFilename(name)
                let isTempFile = !isQueueFile && Self.isTempFilename(name)
                guard isQueueFile || isTempFile else {
                    continue
                }

                var entryStat = stat()
                guard fstatat(streamFD, name, &entryStat, AT_SYMLINK_NOFOLLOW) == 0,
                      (entryStat.st_mode & S_IFMT) == S_IFREG,
                      entryStat.st_uid == getuid() else {
                    continue
                }

                if isTempFile {
                    let modificationDate = Date(timeIntervalSince1970: Self.timestamp(entryStat.st_mtimespec))
                    if currentDate.timeIntervalSince(modificationDate) > tempFileGracePeriod {
                        staleTempNames.append(name)
                    }
                    continue
                }

                candidates.append((name: name, birthTimestamp: Self.timestamp(entryStat.st_birthtimespec)))
            }

            for tempName in staleTempNames {
                var verifyStat = stat()
                guard fstatat(streamFD, tempName, &verifyStat, AT_SYMLINK_NOFOLLOW) == 0,
                      (verifyStat.st_mode & S_IFMT) == S_IFREG,
                      verifyStat.st_uid == getuid() else {
                    continue
                }
                let modificationDate = Date(timeIntervalSince1970: Self.timestamp(verifyStat.st_mtimespec))
                guard currentDate.timeIntervalSince(modificationDate) > tempFileGracePeriod else {
                    continue
                }
                _ = unlinkat(streamFD, tempName, 0)
            }

            candidates.sort { lhs, rhs in
                if lhs.birthTimestamp != rhs.birthTimestamp {
                    return lhs.birthTimestamp < rhs.birthTimestamp
                }
                return lhs.name < rhs.name
            }

            var urls: [URL] = []
            for candidate in candidates {
                let fileDescriptor = openat(
                    streamFD,
                    candidate.name,
                    O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
                )
                guard fileDescriptor >= 0 else {
                    continue
                }

                var fileStat = stat()
                let isOwnedRegularFile = fstat(fileDescriptor, &fileStat) == 0
                    && (fileStat.st_mode & S_IFMT) == S_IFREG
                    && fileStat.st_uid == getuid()
                guard isOwnedRegularFile else {
                    close(fileDescriptor)
                    continue
                }

                let hasPrivatePermissions = (fileStat.st_mode & 0o7777) == 0o600
                let modificationDate = Date(timeIntervalSince1970: Self.timestamp(fileStat.st_mtimespec))
                let isFresh = abs(currentDate.timeIntervalSince(modificationDate)) <= maxAge
                var decodedURL: URL?
                if hasPrivatePermissions,
                   isFresh,
                   fileStat.st_size > 0,
                   fileStat.st_size <= ActionURLCodec.maxEncodedURLBytes,
                   let data = KontextConstants.readAll(from: fileDescriptor, maxBytes: ActionURLCodec.maxEncodedURLBytes),
                   let string = String(data: data, encoding: .utf8),
                   ActionURLCodec.isWithinSizeLimit(string),
                   let url = URL(string: string),
                   ActionURLCodec.isWithinSizeLimit(url),
                   url.scheme?.lowercased() == KontextConstants.urlScheme {
                    decodedURL = url
                }
                close(fileDescriptor)

                if unlinkat(streamFD, candidate.name, 0) == 0, let decodedURL {
                    urls.append(decodedURL)
                }
            }
            return urls
        }
    }

    private static func isQueueFilename(_ name: String) -> Bool {
        guard name.hasSuffix(".url"), !name.contains("/") else {
            return false
        }
        let stem = String(name.dropLast(4))
        return UUID(uuidString: stem) != nil
    }

    private static func isTempFilename(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".tmp"), !name.contains("/") else {
            return false
        }
        let stem = String(name.dropFirst().dropLast(4))
        return UUID(uuidString: stem) != nil
    }

    private static func timestamp(_ spec: timespec) -> TimeInterval {
        TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000
    }

    private func openPinnedQueueDirectory() throws -> Int32 {
        let dirDescriptor: Int32
        let existingDescriptor = open(
            directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        if existingDescriptor >= 0 {
            dirDescriptor = existingDescriptor
        } else if errno == ENOENT {
            do {
                try fileManager.createDirectory(
                    at: directoryURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                throw QueueError.unavailableQueueDirectory
            }
            if mkdir(directoryURL.path, 0o700) != 0 && errno != EEXIST {
                throw QueueError.unavailableQueueDirectory
            }
            let createdDescriptor = open(
                directoryURL.path,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
            guard createdDescriptor >= 0 else {
                throw QueueError.unavailableQueueDirectory
            }
            dirDescriptor = createdDescriptor
        } else {
            throw QueueError.unavailableQueueDirectory
        }

        var dirStat = stat()
        guard fstat(dirDescriptor, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == getuid() else {
            close(dirDescriptor)
            throw QueueError.unavailableQueueDirectory
        }

        onDirectoryOpened()

        if (dirStat.st_mode & 0o7777) != 0o700 {
            guard fchmod(dirDescriptor, 0o700) == 0 else {
                close(dirDescriptor)
                throw QueueError.unavailableQueueDirectory
            }
        }

        return dirDescriptor
    }
}

protocol InstanceActivationChannel: AnyObject {
    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void)
    func postActivationRequest()
    func observeForwardedURLs(_ handler: @escaping @Sendable (URL) -> Void)
    func postForwardedURL(_ url: URL)
}

final class DistributedActivationChannel: InstanceActivationChannel {
    private let name: Notification.Name
    private let forwardedURLName: Notification.Name
    private let center: any InstanceNotificationCenter
    private let pendingURLs: ForwardedURLQueue
    private var activationObserver: (any NSObjectProtocol)?
    private var forwardedURLObserver: (any NSObjectProtocol)?

    init(
        name: Notification.Name,
        forwardedURLName: Notification.Name = InstanceIdentity.forwardedURLNotificationName(),
        center: any InstanceNotificationCenter = DistributedNotificationCenter.default(),
        pendingURLsDirectory: URL = KontextConstants.pendingURLsDirectoryURL(
            in: KontextConstants.hostSupportDirectoryURL()
        )
    ) {
        self.name = name
        self.forwardedURLName = forwardedURLName
        self.center = center
        self.pendingURLs = ForwardedURLQueue(directoryURL: pendingURLsDirectory)
    }

    deinit {
        if let activationObserver {
            center.removeObserver(activationObserver)
        }
        if let forwardedURLObserver {
            center.removeObserver(forwardedURLObserver)
        }
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        activationObserver = center.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { _ in
            handler()
        }
    }

    func postActivationRequest() {
        center.postNotificationName(
            name,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    func observeForwardedURLs(_ handler: @escaping @Sendable (URL) -> Void) {
        let pendingURLs = pendingURLs
        let deliverPendingURLs: @Sendable () -> Void = {
            for url in pendingURLs.drain() {
                handler(url)
            }
        }
        forwardedURLObserver = center.addObserver(
            forName: forwardedURLName,
            object: nil,
            queue: .main
        ) { _ in
            deliverPendingURLs()
        }
        deliverPendingURLs()
    }

    func postForwardedURL(_ url: URL) {
        guard ActionURLCodec.isWithinSizeLimit(url),
              (try? pendingURLs.enqueue(url)) != nil else {
            return
        }
        center.postNotificationName(
            forwardedURLName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

@MainActor
final class SingleInstanceGate {
    enum Claim: Equatable {
        case primary
        case secondary
        case failed
    }

    static let activationAttempts = 4
    static let activationRetryDelay: Duration = .milliseconds(120)

    static let shared = SingleInstanceGate(
        bundleIdentifier: InstanceIdentity.bundleIdentifier
    )

    private let lock: InstanceLock
    private let channel: any InstanceActivationChannel
    private let sleep: @Sendable (Duration) -> Void

    private(set) var claim: Claim?
    private var pendingActivationRequest = false
    private var pendingForwardedURLs: [URL] = []

    var onActivationRequest: (() -> Void)? {
        didSet {
            guard let handler = onActivationRequest,
                  pendingActivationRequest else {
                return
            }
            pendingActivationRequest = false
            handler()
        }
    }

    var onForwardedURL: ((URL) -> Void)? {
        didSet {
            guard let handler = onForwardedURL,
                  !pendingForwardedURLs.isEmpty else {
                return
            }
            let urls = pendingForwardedURLs
            pendingForwardedURLs.removeAll()
            for url in urls {
                handler(url)
            }
        }
    }

    convenience init(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let supportDirectory = KontextConstants.hostSupportDirectoryURL(environment: environment)
        let name = InstanceIdentity.activationNotificationName(
            bundleIdentifier: bundleIdentifier,
            environment: environment
        )
        let forwardedURLName = InstanceIdentity.forwardedURLNotificationName(
            environment: environment
        )
        self.init(
            lock: InstanceLock(
                url: InstanceIdentity.lockURL(
                    bundleIdentifier: bundleIdentifier,
                    environment: environment
                )
            ),
            channel: DistributedActivationChannel(
                name: name,
                forwardedURLName: forwardedURLName,
                pendingURLsDirectory: KontextConstants.pendingURLsDirectoryURL(in: supportDirectory)
            )
        )
    }

    init(
        lock: InstanceLock,
        channel: any InstanceActivationChannel,
        sleep: @escaping @Sendable (Duration) -> Void = { duration in
            let nanoseconds = duration.components.seconds * 1_000_000_000
                + duration.components.attoseconds / 1_000_000_000
            var request = timespec(
                tv_sec: Int(nanoseconds / 1_000_000_000),
                tv_nsec: Int(nanoseconds % 1_000_000_000)
            )
            nanosleep(&request, nil)
        }
    ) {
        self.lock = lock
        self.channel = channel
        self.sleep = sleep
    }

    @discardableResult
    func claimSession() -> Claim {
        if let claim {
            return claim
        }

        let acquired: Bool
        do {
            acquired = try lock.acquire()
        } catch {
            claim = .failed
            return .failed
        }

        guard acquired else {
            claim = .secondary
            return .secondary
        }

        channel.observeActivationRequests { [weak self] in
            MainActor.assumeIsolated {
                self?.handleActivationRequest()
            }
        }
        channel.observeForwardedURLs { [weak self] url in
            MainActor.assumeIsolated {
                self?.handleForwardedURL(url)
            }
        }
        claim = .primary
        return .primary
    }

    func forwardURLToPrimary(_ url: URL) {
        guard ActionURLCodec.isWithinSizeLimit(url) else {
            return
        }
        channel.postForwardedURL(url)
    }

    private func handleActivationRequest() {
        guard let onActivationRequest else {
            pendingActivationRequest = true
            return
        }
        onActivationRequest()
    }

    private func handleForwardedURL(_ url: URL) {
        guard ActionURLCodec.isWithinSizeLimit(url) else {
            return
        }
        guard let onForwardedURL else {
            pendingForwardedURLs.append(url)
            return
        }
        onForwardedURL(url)
    }

    func requestActivationOfRunningInstance() {
        guard claim == .secondary else {
            return
        }
        for attempt in 0..<Self.activationAttempts {
            if attempt > 0 {
                sleep(Self.activationRetryDelay)
            }
            channel.postActivationRequest()
        }
    }
}
