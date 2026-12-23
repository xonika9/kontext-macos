import Foundation
import KontextCore
@testable import Kontext

struct FakeVSCodeLocator: VSCodeLocating {
    let url: URL?

    func locateVSCode() -> URL? {
        url
    }
}

@MainActor
final class UpdateCheckerSpy: UpdateChecking {
    var canCheckForUpdates = true
    var sessionInProgress = false
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}

struct LaunchCall: Equatable, Sendable {
    let bundleIdentifier: String
    let applicationURL: URL
    let targetURLs: [URL]
}

final class FakeAppLauncher: ExternalAppLaunching {
    private let recordedCalls = LockedTestState<[LaunchCall]>([])
    private let launchError: Error?

    init(error: Error? = nil) {
        launchError = error
    }

    var calls: [LaunchCall] {
        recordedCalls.value
    }

    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws {
        recordedCalls.withLock {
            $0.append(
                LaunchCall(
                    bundleIdentifier: bundleIdentifier,
                    applicationURL: applicationURL,
                    targetURLs: targetURLs
                )
            )
        }
        if let launchError {
            throw launchError
        }
    }
}

final class FakeFileRevealer: FileRevealing {
    private let recordedBatches = LockedTestState<[[URL]]>([])

    var revealedBatches: [[URL]] {
        recordedBatches.value
    }

    func reveal(_ urls: [URL]) {
        recordedBatches.withLock { $0.append(urls) }
    }
}

struct ProcessInvocation: Equatable, Sendable {
    let executablePath: String
    let arguments: [String]
}

/// Returns queued results in order, then a successful empty result once the queue is drained.
final class ProcessRunnerSpy: ProcessRunning {
    private struct State {
        var invocations: [ProcessInvocation] = []
        var queuedResults: [ProcessResult] = []
        var runError: Error?
    }

    private let state = LockedTestState(State())

    var invocations: [ProcessInvocation] {
        state.value.invocations
    }

    var runError: Error? {
        get { state.value.runError }
        set { state.withLock { $0.runError = newValue } }
    }

    func enqueue(_ result: ProcessResult) {
        state.withLock { $0.queuedResults.append(result) }
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        try state.withLock { state in
            state.invocations.append(
                ProcessInvocation(executablePath: executablePath, arguments: arguments)
            )
            let result = state.queuedResults.isEmpty
                ? ProcessResult(exitCode: 0)
                : state.queuedResults.removeFirst()
            if let runError = state.runError {
                throw runError
            }
            return result
        }
    }
}

@MainActor
final class LoginItemServiceSpy: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCallCount = 0

    func register() throws {
        registerCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError {
            throw unregisterError
        }
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCallCount += 1
    }
}

final class NotificationPosterSpy: NotificationPosting {
    private let count = LockedTestState(0)

    var postCount: Int {
        count.value
    }

    func postConfigChanged() {
        count.withLock { $0 += 1 }
    }
}

final class WorkspaceOpenerSpy: WorkspaceOpening {
    var shouldSucceed = true
    private(set) var openedURLs: [URL] = []

    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return shouldSucceed
    }
}

final class NotificationCenterSpy: InstanceNotificationCenter, Sendable {
    struct PostedNotification {
        let name: Notification.Name
        let object: String?
        let userInfo: [AnyHashable: Any]?
        let deliverImmediately: Bool
    }

    private final class ObservationToken: NSObject {}

    private struct ObserverEntry {
        let name: Notification.Name?
        let handler: @Sendable (Notification) -> Void
    }

    private let observers = LockedTestState<[ObjectIdentifier: ObserverEntry]>([:])
    private let posted = LockedTestState<[PostedNotification]>([])

    var postedNotifications: [PostedNotification] {
        posted.value
    }

    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        let token = ObservationToken()
        observers.withLock {
            $0[ObjectIdentifier(token)] = ObserverEntry(name: name, handler: block)
        }
        return token
    }

    func removeObserver(_ observer: Any) {
        guard let token = observer as? ObservationToken else {
            return
        }
        observers.withLock { _ = $0.removeValue(forKey: ObjectIdentifier(token)) }
    }

    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    ) {
        posted.withLock {
            $0.append(
                PostedNotification(
                    name: name,
                    object: object,
                    userInfo: userInfo,
                    deliverImmediately: deliverImmediately
                )
            )
        }
    }

    func deliver(_ name: Notification.Name) {
        let handlers = observers.value.values
            .filter { $0.name == nil || $0.name == name }
            .map(\.handler)
        let notification = Notification(name: name, object: nil, userInfo: nil)
        for handler in handlers {
            handler(notification)
        }
    }
}

final class ActivationChannelSpy: InstanceActivationChannel {
    private struct State {
        var activationHandlers: [@Sendable () -> Void] = []
        var urlHandlers: [@Sendable (URL) -> Void] = []
        var postedRequests = 0
        var postedURLs: [URL] = []
    }

    private let state = LockedTestState(State())

    var isObserving: Bool {
        activationObserverCount > 0 && forwardedURLObserverCount > 0
    }

    var activationObserverCount: Int {
        state.value.activationHandlers.count
    }

    var forwardedURLObserverCount: Int {
        state.value.urlHandlers.count
    }

    var postedRequests: Int {
        state.value.postedRequests
    }

    var postedURLs: [URL] {
        state.value.postedURLs
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.activationHandlers.append(handler) }
    }

    func postActivationRequest() {
        state.withLock { $0.postedRequests += 1 }
    }

    func observeForwardedURLs(_ handler: @escaping @Sendable (URL) -> Void) {
        state.withLock { $0.urlHandlers.append(handler) }
    }

    func postForwardedURL(_ url: URL) {
        state.withLock { $0.postedURLs.append(url) }
    }

    func deliverActivationRequest() {
        state.value.activationHandlers.forEach { $0() }
    }

    func deliverForwardedURL(_ url: URL) {
        state.value.urlHandlers.forEach { $0(url) }
    }
}
