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

    func testCoalescingConcurrentRefreshCallsInvokesSingleProbeAndAllowsSubsequentRefresh() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshExtensionOnInit: false)
        fixture.extensionManager.status = .enabled

        let probeStarted = expectation(description: "First status probe starts")
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onQueryStart = {
            probeStarted.fulfill()
        }
        fixture.extensionManager.queryGate = gate

        for _ in 0..<20 {
            model.refresh()
        }

        await fulfillment(of: [probeStarted], timeout: 2)
        XCTAssertEqual(
            fixture.extensionManager.queryCallCount,
            1,
            "Concurrent refresh() calls must coalesce onto a single in-flight probe"
        )

        gate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.queryCallCount, 1)
        XCTAssertEqual(model.extensionStatus, .enabled)

        fixture.extensionManager.onQueryStart = nil
        fixture.extensionManager.queryGate = nil
        fixture.extensionManager.status = .disabled

        model.refresh()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(
            fixture.extensionManager.queryCallCount,
            2,
            "A refresh() after the in-flight probe finishes must start a fresh probe"
        )
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testStaleStatusResponseFinishingAfterReloadDoesNotOverwriteNewerStatus() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshExtensionOnInit: false)

        let staleProbeStarted = expectation(description: "Stale status probe starts")
        let staleProbeGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryHandler = { callIndex in
            switch callIndex {
            case 1:
                staleProbeStarted.fulfill()
                staleProbeGate.wait()
                return .notRegistered
            case 2:
                return .enabled
            default:
                return .disabled
            }
        }

        let staleRefreshTask = model.refreshExtensionStatus()
        await fulfillment(of: [staleProbeStarted], timeout: 2)

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertFalse(model.isReloadingExtension)

        staleProbeGate.signal()
        await staleRefreshTask.value

        XCTAssertEqual(
            model.extensionStatus,
            .enabled,
            "Late status response from an older generation must not overwrite a newer result"
        )

        model.refresh()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testReloadExtensionExposesBusyStateAndResetsOnSuccessAndFailure() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshExtensionOnInit: false)
        XCTAssertFalse(model.isReloadingExtension)

        let successStarted = expectation(description: "First reload enters registerAndEnable")
        let successGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            successStarted.fulfill()
        }
        fixture.extensionManager.registerGate = successGate
        fixture.extensionManager.statusAfterRegister = .enabled

        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)
        await fulfillment(of: [successStarted], timeout: 2)
        XCTAssertTrue(model.isReloadingExtension)

        // Second click while busy is ignored without resetting busy state.
        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)

        successGate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertFalse(model.isReloadingExtension)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
        XCTAssertEqual(fixture.extensionManager.registerCallCount, 1)

        let failureStarted = expectation(description: "Second reload enters registerAndEnable")
        let failureGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            failureStarted.fulfill()
        }
        fixture.extensionManager.registerGate = failureGate
        fixture.extensionManager.registerError = StubError(message: "Registration failed")
        fixture.extensionManager.status = .notRegistered

        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)
        await fulfillment(of: [failureStarted], timeout: 2)
        XCTAssertTrue(model.isReloadingExtension)

        failureGate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertFalse(model.isReloadingExtension)
        XCTAssertEqual(model.extensionStatus, .notRegistered)
        XCTAssertEqual(model.extensionErrorMessage, "Registration failed")
        XCTAssertEqual(fixture.extensionManager.registerCallCount, 2)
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

    // MARK: - Helpers

    private func makeFixture() throws -> Fixture {
        Fixture(directory: try makeTempDirectory(prefix: "kontext-settings"))
    }
}

@MainActor
private struct Fixture {
    let directory: URL
    let configURL: URL
    let templatesURL: URL
    let configStore: KontextConfigStore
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
        updates: UpdateViewModel = UpdateViewModel(),
        refreshExtensionOnInit: Bool = true
    ) -> SettingsViewModel {
        SettingsViewModel(
            configStore: configStore,
            vsCodeLocator: vsCodeLocator,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: loginItemService),
            updates: updates,
            notifications: notifications,
            workspaceOpener: workspaceOpener,
            appBundleURL: Bundle.main.bundleURL,
            templatesDirectoryURL: templatesURL,
            refreshExtensionOnInit: refreshExtensionOnInit
        )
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
    private var storedQueryCallCount = 0
    private var storedOpenSettingsCallCount = 0
    private var storedLastAppBundleURL: URL?
    private var storedStatusRequestsAtRegister: FinderExtensionManager.Status?
    private var storedOnQueryStart: (@Sendable () -> Void)?
    private var storedQueryGate: DispatchSemaphore?
    private var storedQueryHandler: (@Sendable (Int) -> FinderExtensionManager.Status)?
    private var storedOnRegisterStart: (@Sendable () -> Void)?
    private var storedRegisterGate: DispatchSemaphore?
    private var storedLastQueryWasOnMainThread: Bool?

    var onQueryStart: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnQueryStart
        }
        set {
            lock.lock()
            storedOnQueryStart = newValue
            lock.unlock()
        }
    }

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

    var queryHandler: (@Sendable (Int) -> FinderExtensionManager.Status)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedQueryHandler
        }
        set {
            lock.lock()
            storedQueryHandler = newValue
            lock.unlock()
        }
    }

    var queryCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedQueryCallCount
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
        storedQueryCallCount += 1
        let callIndex = storedQueryCallCount
        let current = storedStatus
        let onStart = storedOnQueryStart
        let gate = storedQueryGate
        let handler = storedQueryHandler
        storedLastQueryWasOnMainThread = Thread.isMainThread
        lock.unlock()
        if let handler {
            return handler(callIndex)
        }
        onStart?()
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
