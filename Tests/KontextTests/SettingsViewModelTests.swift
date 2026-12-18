import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

@MainActor
final class SettingsViewModelTests: XCTestCase {
    // MARK: - Actions

    func testTogglingActionPersistsConfigAndPostsReloadNotification() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertEqual(model.actions, KontextConfig.default.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)

        model.setEnabled(true, for: .createFile)

        XCTAssertTrue(model.isEnabled(.createFile))
        XCTAssertTrue(try fixture.configStore.load().actions.contains { $0.id == .createFile && $0.isEnabled })
        XCTAssertEqual(fixture.notifications.postCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.configURL.path))

        model.setEnabled(false, for: .createFile)

        XCTAssertFalse(model.isEnabled(.createFile))
        XCTAssertTrue(try fixture.configStore.load().actions.contains { $0.id == .createFile && !$0.isEnabled })
        XCTAssertEqual(fixture.notifications.postCount, 2)
        XCTAssertNil(model.configErrorMessage)
    }

    func testSettingSameEnabledStateDoesNotWriteOrNotify() {
        let fixture = try? makeFixture()
        guard let fixture else {
            return XCTFail("Unable to create fixture")
        }
        let model = fixture.makeModel()

        model.setEnabled(true, for: .copyPath)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.configURL.path))
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertTrue(model.isEnabled(.copyPath))
    }

    func testReorderingActionsPersistsOrderWhileKeepingEnabledFlags() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        model.setEnabled(true, for: .createFile)
        XCTAssertEqual(fixture.notifications.postCount, 1)

        model.moveActionUp(.createFile)

        let expectedOrder: [ActionID] = [.copyPath, .createFile, .openInVSCode]
        XCTAssertEqual(model.actions.map(\.id), expectedOrder)
        XCTAssertEqual(model.actions.map(\.isEnabled), [true, true, true])
        let persisted = try fixture.configStore.load()
        XCTAssertEqual(persisted.actions.map(\.id), expectedOrder)
        XCTAssertEqual(persisted.actions.map(\.isEnabled), [true, true, true])
        XCTAssertEqual(fixture.notifications.postCount, 2)

        model.moveActionUp(.copyPath)

        XCTAssertEqual(model.actions.map(\.id), expectedOrder)
        XCTAssertEqual(fixture.notifications.postCount, 2)
        XCTAssertFalse(model.canMoveUp(.copyPath))
        XCTAssertTrue(model.canMoveDown(.copyPath))
        XCTAssertFalse(model.canMoveDown(.openInVSCode))
        XCTAssertTrue(model.canMoveUp(.openInVSCode))
    }

    func testMovingDownKeepsFlagsAndUpdatesPersistedOrder() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        model.setEnabled(false, for: .copyPath)
        XCTAssertEqual(fixture.notifications.postCount, 1)

        model.moveActionDown(.openInVSCode)

        XCTAssertEqual(model.actions.map(\.id), [.copyPath, .createFile, .openInVSCode])
        XCTAssertEqual(model.actions.map(\.isEnabled), [false, false, true])
        XCTAssertEqual(try fixture.configStore.load(), KontextConfig(actions: model.actions))
        XCTAssertEqual(fixture.notifications.postCount, 2)
    }

    func testLoadedConfigDrivesInitialActionOrder() throws {
        let fixture = try makeFixture()
        let saved = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true)
        ])
        try fixture.configStore.save(saved)

        let model = fixture.makeModel()

        XCTAssertEqual(model.actions, saved.actions)
        XCTAssertTrue(model.isEnabled(.createFile))
        XCTAssertFalse(model.isEnabled(.openInVSCode))
    }

    // MARK: - VS Code detection

    func testReportsVSCodeAvailability() throws {
        let fixture = try makeFixture()
        let vscodeURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")

        let installed = fixture.makeModel(vsCodeLocator: FakeVSCodeLocator(url: vscodeURL))
        XCTAssertTrue(installed.isVSCodeInstalled)

        let locator = VSCodeLocatorSpy(url: nil)
        let missing = fixture.makeModel(vsCodeLocator: locator)
        XCTAssertFalse(missing.isVSCodeInstalled)

        locator.url = vscodeURL
        missing.refreshVSCodeStatus()
        XCTAssertTrue(missing.isVSCodeInstalled)
    }

    // MARK: - Templates

    func testOpenTemplatesFolderCreatesDirectoryAndOpensIt() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.openTemplatesFolder()

        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.templatesURL.path))
        XCTAssertEqual(fixture.workspaceOpener.openedURLs, [fixture.templatesURL])
    }

    // MARK: - Finder extension

    func testRefreshingAndEnablingExtensionUpdatesStatus() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        fixture.extensionManager.statusAfterRegister = .enabled
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        fixture.extensionManager.status = .disabled
        model.refreshExtensionStatus()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .disabled)

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.registerCallCount, 1)
        XCTAssertEqual(fixture.extensionManager.lastAppBundleURL, Bundle.main.bundleURL)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
        XCTAssertEqual(
            fixture.extensionManager.statusRequestsAtRegister,
            .disabled,
            "Registration runs before the status is refreshed"
        )
    }

    func testExtensionRegistrationFailureIsReportedAndStatusStillRefreshes() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        fixture.extensionManager.registerError = StubError(message: "Registration failed")
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        fixture.extensionManager.status = .disabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .disabled)
        XCTAssertEqual(model.extensionErrorMessage, "Registration failed")

        fixture.extensionManager.registerError = nil
        fixture.extensionManager.statusAfterRegister = .enabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
    }

    func testRefreshExtensionStatusDuringReloadDoesNotLoseReloadErrorOrStatus() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        let started = expectation(description: "Reload task enters registerAndEnable")
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            started.fulfill()
        }
        fixture.extensionManager.registerGate = gate
        fixture.extensionManager.registerError = StubError(message: "Reload failed")
        fixture.extensionManager.status = .disabled

        model.reloadExtension()
        await fulfillment(of: [started], timeout: 2)

        // Simulates reopening the Settings popover while reloadExtension() is in flight.
        let coalescedTask = model.refreshExtensionStatus()
        gate.signal()
        await coalescedTask.value
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionErrorMessage, "Reload failed")
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testExtensionStatusRefreshIsOffMainActorAndDoesNotBlock() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .enabled
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryGate = gate
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            gate.signal()
        }
        let model = fixture.makeModel()

        XCTAssertEqual(
            model.extensionStatus,
            .unknown,
            "Cached status is returned immediately while the status query is still pending"
        )
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertFalse(
            try XCTUnwrap(fixture.extensionManager.lastQueryWasOnMainThread),
            "Status queries must run off the main thread"
        )
    }

    func testOpenExtensionSettingsDelegatesToManager() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.openExtensionSettings()

        XCTAssertEqual(fixture.extensionManager.openSettingsCallCount, 1)
    }

    // MARK: - Login item

    func testLoginItemErrorIsReportedAndLeavesToggleOff() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.registerError = StubError(message: "Login item failed")
        let model = fixture.makeModel()
        XCTAssertFalse(model.launchAtLogin)

        model.setLaunchAtLogin(true)

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertEqual(model.loginItemErrorMessage, "Login item failed")
        XCTAssertEqual(fixture.loginItemService.registerCount, 1)

        fixture.loginItemService.registerError = nil
        model.setLaunchAtLogin(true)

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertEqual(fixture.loginItemService.status, .enabled)
        XCTAssertEqual(fixture.loginItemService.registerCount, 2)
    }

    func testDisablingLaunchAtLoginUnregistersAndReportsErrors() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.status = .enabled
        let model = fixture.makeModel()
        XCTAssertTrue(model.launchAtLogin)

        model.setLaunchAtLogin(false)

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertEqual(fixture.loginItemService.unregisterCount, 1)

        fixture.loginItemService.status = .enabled
        fixture.loginItemService.unregisterError = StubError(message: "Couldn't disable")
        model.refreshLoginItemStatus()
        model.setLaunchAtLogin(false)

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertEqual(model.loginItemErrorMessage, "Couldn't disable")
    }

    func testApprovalStateIsExposedAndSettingsOpenRequested() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.status = .requiresApproval
        let model = fixture.makeModel()

        XCTAssertTrue(model.loginItemRequiresApproval)
        XCTAssertTrue(model.launchAtLogin)

        model.openLoginItemSettings()
        XCTAssertEqual(fixture.loginItemService.openSettingsCallCount, 1)
    }

    // MARK: - Updates

    func testUpdateStatusMessageReflectsUpdateViewModelState() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertNil(model.updateStatusMessage)
        XCTAssertFalse(model.updateStatusIsError)
        XCTAssertFalse(model.canCheckForUpdates)

        let checker = UpdateCheckerSpy()
        model.updates.attach(checker)
        XCTAssertTrue(model.canCheckForUpdates)
        model.updates.checkForUpdates()
        XCTAssertEqual(model.updateStatusMessage, "Checking for updates…")
        XCTAssertFalse(model.canCheckForUpdates)

        model.updates.handle(.noUpdateFound)
        XCTAssertEqual(model.updateStatusMessage, "Kontext is up to date.")
        XCTAssertFalse(model.updateStatusIsError)

        model.updates.checkForUpdates()
        model.updates.handle(.foundUpdate(version: "26.12.18.1"))
        XCTAssertEqual(model.updateStatusMessage, "Version 26.12.18.1 is available.")

        model.updates.checkForUpdates()
        model.updates.handle(.failed(message: "Couldn't check"))
        XCTAssertEqual(model.updateStatusMessage, "Couldn't check")
        XCTAssertTrue(model.updateStatusIsError)
    }

    func testCheckForUpdatesDelegatesToUpdateViewModel() throws {
        let fixture = try makeFixture()
        let checker = UpdateCheckerSpy()
        let model = fixture.makeModel()
        model.updates.attach(checker)

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertEqual(model.updates.state, .checking)
    }

    func testInstalledVersionComesFromUpdateViewModel() throws {
        let fixture = try makeFixture()
        let updates = UpdateViewModel(installedVersion: "26.12.17.1", canonicalVersion: "26.12.17.1")
        let model = fixture.makeModel(updates: updates)
        XCTAssertEqual(model.installedVersion, "26.12.17.1")
    }

    // MARK: - Startup preparation failures

    func testIPCTokenPreparationFailureSurfacesSafeMessageSurvivesRefreshAndClearsOnRetry() async throws {
        let fixture = try makeFixture()
        let secretPath = "/Users/private-user/Library/Application Support/Kontext/.ipc.token.secret.tmp"
        let secretToken = "deadbeef0123456789abcdef0123456789abcdef0123456789abcdef01234567"
        fixture.tokenStore.ensureError = IPCTokenStoreError.writeFailed("\(secretPath) token=\(secretToken)")

        let model = fixture.makeModel()
        XCTAssertNil(model.ipcTokenErrorMessage)

        XCTAssertFalse(model.prepareIPCToken())
        let message = try XCTUnwrap(model.ipcTokenErrorMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.contains(secretPath))
        XCTAssertFalse(message.contains(secretToken))
        XCTAssertFalse(message.contains("writeFailed"))
        XCTAssertNil(model.extensionErrorMessage)

        // Routine refresh (e.g. reopening the Settings popover) must not erase the unresolved failure.
        model.refresh()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        // Failed retry keeps the error active.
        model.retryIPCTokenPreparation()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        // Successful retry clears the error cleanly.
        fixture.tokenStore.ensureError = nil
        model.retryIPCTokenPreparation()
        XCTAssertNil(model.ipcTokenErrorMessage)
    }

    func testAppDelegateStartupTokenFailureWithRealUnwritablePathNeverLeaksPathAndClearsOnRecovery() async throws {
        let fixture = try makeFixture()
        let blockingFileURL = fixture.directory.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockingFileURL)
        let unwritableTokenURL = blockingFileURL.appendingPathComponent("ipc.token")
        let realTokenStore = IPCTokenStore(fileURL: unwritableTokenURL)

        let suiteName = "KontextTests.StartupToken.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        let extensionManager = FinderExtensionManager(
            runner: StartupProcessRunnerSpy(),
            userDefaults: defaults,
            environment: [:]
        )

        let delegate = AppDelegate(
            tokenStore: realTokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: fixture.directory,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        delegate.prepareSupportDirectory()

        let message = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertFalse(message.contains(fixture.directory.path))
        XCTAssertFalse(message.contains("not-a-directory"))
        XCTAssertFalse(message.contains("ipc.token"))

        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, message)

        // Remove the blocking file so the parent directory can be created on retry.
        try FileManager.default.removeItem(at: blockingFileURL)
        delegate.settings.retryIPCTokenPreparation()
        XCTAssertNil(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotNil(realTokenStore.readToken())
    }

    func testAutomaticExtensionRegistrationFailureSurfacesSafeMessageSurvivesRefreshAndClearsOnRecovery() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        let suiteName = "KontextTests.AutoRegFail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }

        let runner = StartupProcessRunnerSpy()
        // lsregister fails during automatic registration; pluginkit status query succeeds.
        runner.enqueue(ProcessResult(exitCode: 2, standardOutput: "", standardError: "/secret/lsregister/failure"))
        runner.enqueue(ProcessResult(exitCode: 0, standardOutput: ""))

        let extensionManager = FinderExtensionManager(
            runner: runner,
            userDefaults: defaults,
            environment: [:]
        )

        let delegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        await delegate.registerExtensionIfNeeded()?.value
        await delegate.settings.waitForExtensionStatusRefresh()

        let regMessage = try XCTUnwrap(delegate.settings.extensionErrorMessage)
        XCTAssertFalse(regMessage.isEmpty)
        XCTAssertFalse(regMessage.contains(appBundleURL.path))
        XCTAssertFalse(regMessage.contains("lsregister"))
        XCTAssertFalse(regMessage.contains("pluginkit"))
        XCTAssertFalse(regMessage.contains("/secret/"))
        XCTAssertNil(delegate.settings.ipcTokenErrorMessage)

        // Distinct from IPC token failure message.
        fixture.tokenStore.ensureError = IPCTokenStoreError.atomicReplaceFailed(EACCES)
        delegate.prepareSupportDirectory()
        let tokenMessage = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotEqual(regMessage, tokenMessage)

        // Routine refresh must not erase either unresolved startup failure.
        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.extensionErrorMessage, regMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)

        // Successful Reload clears the automatic registration failure while keeping unrelated token failure intact.
        delegate.settings.reloadExtension()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(delegate.settings.extensionErrorMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)
    }

    func testNormalStartupAndSmokeSkipProduceNoFalseRegistrationError() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        // 1. Normal startup (first registration succeeds) -> no error.
        let normalSuite = "KontextTests.AutoRegNormal.\(UUID().uuidString)"
        let normalDefaults = try XCTUnwrap(UserDefaults(suiteName: normalSuite))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: normalSuite)
        }
        let normalRunner = StartupProcessRunnerSpy()
        let normalManager = FinderExtensionManager(
            runner: normalRunner,
            userDefaults: normalDefaults,
            environment: [:]
        )
        let normalDelegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: normalManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        normalDelegate.prepareSupportDirectory()
        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.ipcTokenErrorMessage)
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        // 2. Subsequent startup with matching registered version (deliberate skip) -> no error.
        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        // 3. KONTEXT_SMOKE_SKIP_REGISTRATION=1 (deliberate skip) -> no error even if runner would fail.
        let skipSuite = "KontextTests.AutoRegSkip.\(UUID().uuidString)"
        let skipDefaults = try XCTUnwrap(UserDefaults(suiteName: skipSuite))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: skipSuite)
        }
        let failingIfCalledRunner = StartupProcessRunnerSpy()
        failingIfCalledRunner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let skipManager = FinderExtensionManager(
            runner: failingIfCalledRunner,
            userDefaults: skipDefaults,
            environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
        )
        let skipDelegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: skipManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        await skipDelegate.registerExtensionIfNeeded()?.value
        await skipDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(skipDelegate.settings.extensionErrorMessage)
    }

    // MARK: - Helpers

    private func makeFixture() throws -> Fixture {
        Fixture(directory: try makeTempDirectory(prefix: "kontext-settings"))
    }

    private func makeFakeAppBundle(in directory: URL) throws -> URL {
        let appBundleURL = directory.appendingPathComponent("Kontext.app", isDirectory: true)
        let appexURL = appBundleURL.appendingPathComponent(
            FinderExtensionManager.appExtensionRelativePath,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: appexURL, withIntermediateDirectories: true)
        return appBundleURL
    }
}

@MainActor
private struct Fixture {
    let directory: URL
    let configURL: URL
    let templatesURL: URL
    let configStore: KontextConfigStore
    let tokenStore = IPCTokenStoreSpy()
    let notifications = NotificationPosterSpy()
    let extensionManager = FinderExtensionManagerSpy()
    let loginItemService = LoginItemServiceSpy()
    let workspaceOpener = WorkspaceOpenerSpy()

    init(directory: URL) {
        self.directory = directory
        configURL = directory.appendingPathComponent("config.json")
        templatesURL = directory.appendingPathComponent("Templates", isDirectory: true)
        configStore = KontextConfigStore(fileURL: configURL)
    }

    func makeModel(
        vsCodeLocator: any VSCodeLocating = FakeVSCodeLocator(url: nil),
        updates: UpdateViewModel = UpdateViewModel()
    ) -> SettingsViewModel {
        SettingsViewModel(
            configStore: configStore,
            tokenStore: tokenStore,
            vsCodeLocator: vsCodeLocator,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: loginItemService),
            updates: updates,
            notifications: notifications,
            workspaceOpener: workspaceOpener,
            appBundleURL: Bundle.main.bundleURL,
            templatesDirectoryURL: templatesURL
        )
    }
}

private final class IPCTokenStoreSpy: IPCTokenManaging {
    var ensureError: Error?
    var token: String? = String(repeating: "a", count: IPCTokenStore.tokenHexLength)
    private(set) var ensureCallCount = 0

    @discardableResult
    func ensureToken() throws -> String {
        ensureCallCount += 1
        if let ensureError {
            throw ensureError
        }
        let resolved = token ?? IPCTokenStore.generateToken()
        token = resolved
        return resolved
    }

    func readToken() -> String? {
        token
    }
}

private final class StartupProcessRunnerSpy: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedResults: [ProcessResult] = []

    func enqueue(_ result: ProcessResult) {
        lock.lock()
        queuedResults.append(result)
        lock.unlock()
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        _ = executablePath
        _ = arguments
        lock.lock()
        let result = queuedResults.isEmpty ? ProcessResult(exitCode: 0) : queuedResults.removeFirst()
        lock.unlock()
        return result
    }
}

private struct StubError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class VSCodeLocatorSpy: VSCodeLocating, @unchecked Sendable {
    private let lock = NSLock()
    private var storedURL: URL?

    init(url: URL?) {
        storedURL = url
    }

    var url: URL? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedURL
        }
        set {
            lock.lock()
            storedURL = newValue
            lock.unlock()
        }
    }

    func locateVSCode() -> URL? { url }
}

private final class NotificationPosterSpy: NotificationPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var postCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func postConfigChanged() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class WorkspaceOpenerSpy: WorkspaceOpening {
    private(set) var openedURLs: [URL] = []

    @discardableResult
    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return true
    }
}

private final class FinderExtensionManagerSpy: FinderExtensionManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatus: FinderExtensionManager.Status = .unknown
    private var storedRegisterError: Error?
    private var storedRegisterCallCount = 0
    private var storedOpenSettingsCallCount = 0
    private var storedLastAppBundleURL: URL?
    private var storedStatusRequestsAtRegister: FinderExtensionManager.Status?
    private var storedQueryGate: DispatchSemaphore?
    private var storedOnRegisterStart: (@Sendable () -> Void)?
    private var storedRegisterGate: DispatchSemaphore?
    private var storedLastQueryWasOnMainThread: Bool?

    var queryGate: DispatchSemaphore? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedQueryGate
        }
        set {
            lock.lock()
            storedQueryGate = newValue
            lock.unlock()
        }
    }

    var onRegisterStart: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnRegisterStart
        }
        set {
            lock.lock()
            storedOnRegisterStart = newValue
            lock.unlock()
        }
    }

    var registerGate: DispatchSemaphore? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedRegisterGate
        }
        set {
            lock.lock()
            storedRegisterGate = newValue
            lock.unlock()
        }
    }

    var lastQueryWasOnMainThread: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastQueryWasOnMainThread
    }

    var status: FinderExtensionManager.Status {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedStatus
        }
        set {
            lock.lock()
            storedStatus = newValue
            lock.unlock()
        }
    }

    var registerError: Error? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedRegisterError
        }
        set {
            lock.lock()
            storedRegisterError = newValue
            lock.unlock()
        }
    }

    var statusAfterRegister: FinderExtensionManager.Status = .unknown

    var registerCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedRegisterCallCount
    }

    var openSettingsCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedOpenSettingsCallCount
    }

    var lastAppBundleURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastAppBundleURL
    }

    var statusRequestsAtRegister: FinderExtensionManager.Status? {
        lock.lock()
        defer { lock.unlock() }
        return storedStatusRequestsAtRegister
    }

    func currentStatus() -> FinderExtensionManager.Status {
        lock.lock()
        let current = storedStatus
        let gate = storedQueryGate
        storedLastQueryWasOnMainThread = Thread.isMainThread
        lock.unlock()
        gate?.wait()
        return current
    }

    func registerAndEnable(appBundleURL: URL) throws {
        lock.lock()
        let onStart = storedOnRegisterStart
        let gate = storedRegisterGate
        lock.unlock()

        onStart?()
        gate?.wait()

        lock.lock()
        let error = storedRegisterError
        storedRegisterCallCount += 1
        storedLastAppBundleURL = appBundleURL
        storedStatusRequestsAtRegister = storedStatus
        let nextStatus = statusAfterRegister
        if error == nil {
            storedStatus = nextStatus
        }
        lock.unlock()
        if let error {
            throw error
        }
    }

    func openExtensionSettings() {
        lock.lock()
        storedOpenSettingsCallCount += 1
        lock.unlock()
    }
}

@MainActor
private final class LoginItemServiceSpy: LoginItemServicing {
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
