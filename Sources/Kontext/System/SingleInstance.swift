import Darwin
import Foundation
import KontextCore

final class InstanceLock {
    enum Failure: Error, Equatable {
        case unavailableLockFile
    }

    private let url: URL
    private let fileManager: FileManager
    private let flockOperation: @Sendable (Int32, Int32) -> Int32
    private var descriptor: Int32 = -1

    init(
        url: URL,
        fileManager: FileManager = .default,
        flockOperation: @escaping @Sendable (Int32, Int32) -> Int32 = { descriptor, operation in
            flock(descriptor, operation)
        }
    ) {
        self.url = url
        self.fileManager = fileManager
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

        do {
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw Failure.unavailableLockFile
        }

        let opened = open(
            url.path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard opened >= 0 else {
            throw Failure.unavailableLockFile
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

    static func lockURL(bundleIdentifier: String) -> URL {
        KontextConstants.supportDirectoryURL()
            .appendingPathComponent("\(bundleIdentifier).instance.lock", isDirectory: false)
    }

    static func activationNotificationName(
        bundleIdentifier: String
    ) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).activateRunningInstance")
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
    enum QueueError: Error {
        case unavailableQueueDirectory
        case writeFailed
    }

    static let defaultMaxAge: TimeInterval = 15
    static let defaultTempFileGracePeriod: TimeInterval = 60

    private let directoryURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval
    private let tempFileGracePeriod: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    init(
        directoryURL: URL = KontextConstants.pendingURLsDirectoryURL(),
        fileManager: FileManager = .default,
        maxAge: TimeInterval = ForwardedURLQueue.defaultMaxAge,
        tempFileGracePeriod: TimeInterval = ForwardedURLQueue.defaultTempFileGracePeriod,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.maxAge = maxAge
        self.tempFileGracePeriod = tempFileGracePeriod
        self.now = now
    }

    func enqueue(_ url: URL) throws {
        try lock.withLock {
            try prepareDirectory()
            let identifier = UUID().uuidString
            let tempURL = directoryURL.appendingPathComponent(".\(identifier).tmp", isDirectory: false)
            let finalURL = directoryURL.appendingPathComponent("\(identifier).url", isDirectory: false)
            let data = Data(url.absoluteString.utf8)

            let descriptor = open(
                tempURL.path,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                0o600
            )
            guard descriptor >= 0 else {
                throw QueueError.writeFailed
            }
            var shouldRemoveTemp = true
            defer {
                if shouldRemoveTemp {
                    unlink(tempURL.path)
                }
            }

            guard fchmod(descriptor, 0o600) == 0, Self.writeAll(data, to: descriptor) else {
                close(descriptor)
                throw QueueError.writeFailed
            }
            close(descriptor)

            guard rename(tempURL.path, finalURL.path) == 0 else {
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
                   let data = Self.readAll(from: fileDescriptor, maxBytes: ActionURLCodec.maxEncodedURLBytes),
                   let string = String(data: data, encoding: .utf8),
                   let url = URL(string: string),
                   url.scheme?.lowercased() == KontextConstants.urlScheme {
                    decodedURL = url
                }
                close(fileDescriptor)

                // Only regular files matched by UUID.url are unlinked, never directories.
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

    private static func readAll(from descriptor: Int32, maxBytes: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > maxBytes {
                    return nil
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    private func prepareDirectory() throws {
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw QueueError.unavailableQueueDirectory
        }
        let values = try? directoryURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        guard values?.isDirectory == true, values?.isSymbolicLink != true else {
            throw QueueError.unavailableQueueDirectory
        }
        let attributes = try? fileManager.attributesOfItem(atPath: directoryURL.path)
        let currentMode = (attributes?[.posixPermissions] as? NSNumber)?.intValue
        if currentMode != 0o700 {
            do {
                try fileManager.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: directoryURL.path
                )
            } catch {
                throw QueueError.unavailableQueueDirectory
            }
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        guard !data.isEmpty else {
            return true
        }
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(descriptor, baseAddress + offset, rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }
                if written == 0 {
                    return false
                }
                offset += written
            }
            return true
        }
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
        forwardedURLName: Notification.Name = KontextConstants.forwardedURLNotification,
        center: any InstanceNotificationCenter = DistributedNotificationCenter.default(),
        pendingURLsDirectory: URL = KontextConstants.pendingURLsDirectoryURL()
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
        guard (try? pendingURLs.enqueue(url)) != nil else {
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

    /// A copy that loses the race may reach the notification bus before the
    /// winner has finished subscribing, so the request is repeated over a short
    /// window. Showing the window twice is harmless; missing it is not.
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

    convenience init(bundleIdentifier: String) {
        let name = InstanceIdentity.activationNotificationName(
            bundleIdentifier: bundleIdentifier
        )
        self.init(
            lock: InstanceLock(
                url: InstanceIdentity.lockURL(bundleIdentifier: bundleIdentifier)
            ),
            channel: DistributedActivationChannel(name: name)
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
            requestActivationOfRunningInstance()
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
        guard let onForwardedURL else {
            pendingForwardedURLs.append(url)
            return
        }
        onForwardedURL(url)
    }

    private func requestActivationOfRunningInstance() {
        for attempt in 0..<Self.activationAttempts {
            if attempt > 0 {
                sleep(Self.activationRetryDelay)
            }
            channel.postActivationRequest()
        }
    }
}
