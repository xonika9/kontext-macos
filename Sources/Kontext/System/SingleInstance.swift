import Darwin
import Foundation
import KontextCore

/// Whole-file advisory lock used to claim the right to be the running copy of
/// the application. The kernel drops the lock when the owning process dies, so
/// a crash never leaves a stale claim that has to be cleaned up by hand.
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

    /// Returns `true` when this lock now owns the file, `false` when another
    /// live owner already holds it. The check and the claim happen in a single
    /// kernel operation, so two copies starting at the same moment cannot both
    /// succeed.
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

/// Identity of the application for single-instance purposes. It is derived from
/// the bundle identifier rather than the process name or the path on disk, so
/// two copies of the same application started from different folders still
/// recognise each other, and an unrelated process that happens to share a name
/// does not.
enum InstanceIdentity {
    static let fallbackBundleIdentifier = KontextConstants.appBundleIdentifier

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? fallbackBundleIdentifier
    }

    static func lockURL(
        bundleIdentifier: String,
        fileManager: FileManager = .default
    ) -> URL {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return applicationSupport
            .appendingPathComponent("Kontext", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).instance.lock")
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

/// Private on-disk queue for `kontext://` URLs handed from a short-lived
/// secondary instance to the session owner. Distributed notifications carry
/// no payload, so the IPC token never crosses the notification bus.
final class ForwardedURLQueue: @unchecked Sendable {
    enum QueueError: Error {
        case unavailableQueueDirectory
        case writeFailed
    }

    static let defaultMaxAge: TimeInterval = 15

    private let directoryURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    init(
        directoryURL: URL = KontextConstants.pendingURLsDirectoryURL(),
        fileManager: FileManager = .default,
        maxAge: TimeInterval = ForwardedURLQueue.defaultMaxAge,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.maxAge = maxAge
        self.now = now
    }

    func enqueue(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }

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

    func drain() -> [URL] {
        lock.lock()
        defer { lock.unlock() }

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .creationDateKey,
            .contentModificationDateKey
        ]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let sortedEntries = entries
            .filter { $0.pathExtension == "url" }
            .sorted { lhs, rhs in
                let lhsValues = try? lhs.resourceValues(forKeys: resourceKeys)
                let rhsValues = try? rhs.resourceValues(forKeys: resourceKeys)
                let lhsDate = lhsValues?.creationDate ?? .distantPast
                let rhsDate = rhsValues?.creationDate ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate < rhsDate
                }
                return lhs.lastPathComponent < rhs.lastPathComponent
            }

        let currentDate = now()
        var urls: [URL] = []
        for entry in sortedEntries {
            let values = try? entry.resourceValues(forKeys: resourceKeys)
            let timestamp = values?.contentModificationDate ?? values?.creationDate
            let isFresh = timestamp.map { abs(currentDate.timeIntervalSince($0)) <= maxAge } ?? false
            if isFresh,
               values?.isRegularFile == true, values?.isSymbolicLink != true,
               let data = try? Data(contentsOf: entry),
               let string = String(data: data, encoding: .utf8),
               let url = URL(string: string),
               url.scheme?.lowercased() == KontextConstants.urlScheme {
                urls.append(url)
            }
            try? fileManager.removeItem(at: entry)
        }
        return urls
    }

    private func prepareDirectory() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw QueueError.unavailableQueueDirectory
            }
            let values = try? directoryURL.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                throw QueueError.unavailableQueueDirectory
            }
        } else {
            do {
                try fileManager.createDirectory(
                    at: directoryURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw QueueError.unavailableQueueDirectory
            }
        }
        do {
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directoryURL.path
            )
        } catch {
            throw QueueError.unavailableQueueDirectory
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

/// Message channel between a copy that is starting up and the copy that is
/// already running. Extracted as a protocol so the decision logic can be
/// exercised without touching the real per-session notification bus.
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

/// Decides whether this copy of the application may continue starting up.
@MainActor
final class SingleInstanceGate {
    enum Claim: Equatable {
        /// This copy owns the session and must finish starting up.
        case primary
        /// Another copy owns the session; this one has asked it to come
        /// forward and must exit before it creates any working components.
        case secondary
        /// The lock could not be used at all; this copy must exit with an
        /// error without touching the notification channel or another path.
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

    /// Called on the running copy when another copy asks it to come forward.
    /// A request that arrives before a handler is attached is remembered and
    /// delivered once, so a secondary copy starting during launch is not lost.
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

    /// Called on the running copy when a secondary copy forwards a `kontext://`
    /// URL. URLs that arrive before a handler is attached are buffered in order
    /// and delivered once the handler attaches.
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

    /// Claims the session. On `.secondary` the caller must terminate without
    /// creating a status item, observers or network clients.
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

    /// Sends a captured URL from a secondary copy to the running primary copy.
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
