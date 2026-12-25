import Darwin
import Foundation
import KontextCore
import XCTest
@testable import Kontext

let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

extension XCTestCase {
    func makeTempDirectory(prefix: String = "KontextTests") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    func makeSizedKontextURL(
        byteCount: Int,
        token: String = String(repeating: "a1b2c3d4", count: 8)
    ) -> URL {
        let prefix = "kontext://run?action=copyPath&token=\(token)&target=%2F"
        let paddingCount = byteCount - prefix.utf8.count
        precondition(paddingCount >= 0, "byteCount must be at least \(prefix.utf8.count)")
        let urlString = prefix + String(repeating: "a", count: paddingCount)
        let url = URL(string: urlString)!
        XCTAssertEqual(url.absoluteString.utf8.count, byteCount)
        return url
    }

    func makeFakeAppBundle(in directory: URL) throws -> URL {
        let appBundleURL = directory.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: FinderExtensionManager.appExtensionURL(in: appBundleURL),
            withIntermediateDirectories: true
        )
        return appBundleURL
    }

    /// Builds an `AppDelegate` whose files live under `root` and whose system services are all stubbed.
    @MainActor
    func makeIsolatedAppDelegate(
        root: URL? = nil,
        tokenStore: (any IPCTokenManaging)? = nil,
        configStore: KontextConfigStore? = nil,
        extensionManager: FinderExtensionManager? = nil,
        loginItemService: LoginItemServiceSpy? = nil,
        executor: ActionExecutor? = nil,
        earlyURLInterceptor: EarlyURLInterceptor = EarlyURLInterceptor(),
        singleInstanceGate: SingleInstanceGate? = nil,
        vsCodeLocator: any VSCodeLocating = FakeVSCodeLocator(url: nil),
        tokenReader: (() -> String?)? = nil,
        appBundleURL: URL? = nil,
        terminationGracePeriod: TimeInterval = 5,
        replyToTermination: @escaping @MainActor (Bool) -> Void = { _ in },
        reduceMotionEnabled: @escaping @MainActor () -> Bool = { false },
        workspaceNotificationCenter: NotificationCenter = NotificationCenter()
    ) throws -> AppDelegate {
        let root = try root ?? makeTempDirectory(prefix: "kontext-appdelegate")
        let templatesURL = root.appendingPathComponent("Templates", isDirectory: true)
        return AppDelegate(
            tokenStore: tokenStore ?? IPCTokenStore(fileURL: root.appendingPathComponent("ipc.token")),
            configStore: configStore ?? KontextConfigStore(fileURL: root.appendingPathComponent("config.json")),
            extensionManager: extensionManager ?? FinderExtensionManager(
                runner: ProcessRunnerSpy(),
                userDefaults: InMemoryUserDefaults(),
                environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
            ),
            loginItem: LoginItemController(service: loginItemService ?? LoginItemServiceSpy()),
            updates: UpdateViewModel(),
            executor: executor ?? ActionExecutor(
                vsCodeLocator: vsCodeLocator,
                launcher: FakeAppLauncher(),
                fileRevealer: FakeFileRevealer(),
                templatesDirectoryURL: templatesURL
            ),
            earlyURLInterceptor: earlyURLInterceptor,
            singleInstanceGate: singleInstanceGate ?? SingleInstanceGate(
                lock: InstanceLock(url: root.appendingPathComponent("instance.lock")),
                channel: ActivationChannelSpy(),
                sleep: { _ in }
            ),
            vsCodeLocator: vsCodeLocator,
            notifications: NotificationPosterSpy(),
            workspaceOpener: WorkspaceOpenerSpy(),
            tokenReader: tokenReader,
            appBundleURL: appBundleURL ?? root,
            templatesDirectoryURL: templatesURL,
            currentVersion: "26.12.18.1",
            terminationGracePeriod: terminationGracePeriod,
            replyToTermination: replyToTermination,
            reduceMotionEnabled: reduceMotionEnabled,
            workspaceNotificationCenter: workspaceNotificationCenter
        )
    }
}

final class LockedTestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initialValue: Value) {
        storage = initialValue
    }

    var value: Value {
        lock.withLock { storage }
    }

    @discardableResult
    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock {
            try body(&storage)
        }
    }
}

/// Keeps values in memory: a suite-backed `UserDefaults` leaves a plist in `~/Library/Preferences`
/// even after `removePersistentDomain(forName:)`.
final class InMemoryUserDefaults: UserDefaults, @unchecked Sendable {
    private let values = LockedTestState<[String: Any]>([:])

    override func string(forKey defaultName: String) -> String? {
        values.value[defaultName] as? String
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        values.withLock { $0[defaultName] = value }
    }

    override func removeObject(forKey defaultName: String) {
        values.withLock { $0[defaultName] = nil }
    }
}

func assertErrorExcludesMarker(
    _ error: Error,
    marker: String,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertFalse(String(describing: error).contains(marker), "String(describing:) leaked marker", file: file, line: line)
    XCTAssertFalse(String(reflecting: error).contains(marker), "String(reflecting:) leaked marker", file: file, line: line)
    XCTAssertFalse(error.localizedDescription.contains(marker), "localizedDescription leaked marker", file: file, line: line)
}

func lstatItem(at url: URL) throws -> stat {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return info
}

func posixPermissions(at url: URL) throws -> mode_t {
    try lstatItem(at: url).st_mode & 0o7777
}

func encodePlist(_ dictionary: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
}
