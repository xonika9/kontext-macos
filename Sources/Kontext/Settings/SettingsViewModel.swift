import AppKit
import Foundation
import KontextCore
import Observation

protocol IPCTokenManaging {
    @discardableResult
    func ensureToken() throws -> String
    func readToken() -> String?
}

extension IPCTokenStore: IPCTokenManaging {}

protocol FinderExtensionManaging: AnyObject, Sendable {
    func currentStatus() -> FinderExtensionManager.Status
    func registerAndEnable(appBundleURL: URL) throws
    func recordSuccessfulRegistration(currentVersion: String, appBundleURL: URL)
    func openExtensionSettings()
}

extension FinderExtensionManaging {
    func recordSuccessfulRegistration(currentVersion: String, appBundleURL: URL) {}
}

extension FinderExtensionManager: FinderExtensionManaging {}

protocol WorkspaceOpening: AnyObject {
    func open(_ url: URL) -> Bool
}

final class SystemWorkspaceOpener: WorkspaceOpening {
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

protocol NotificationPosting: Sendable {
    func postConfigChanged()
}

struct DistributedNotificationPoster: NotificationPosting {
    func postConfigChanged() {
        DistributedNotificationCenter.default().postNotificationName(
            KontextConstants.configChangedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

@Observable
@MainActor
final class SettingsViewModel {
    private(set) var actions: [ActionEntry]
    private(set) var isVSCodeInstalled: Bool
    private(set) var extensionStatus: FinderExtensionManager.Status
    private(set) var extensionErrorMessage: String?
    private(set) var isReloadingExtension = false
    private(set) var loginItemStatus: LoginItemController.Status
    private(set) var loginItemErrorMessage: String?
    private(set) var configErrorMessage: String?
    private(set) var actionErrorMessage: String?
    private(set) var templatesErrorMessage: String?
    private(set) var ipcTokenErrorMessage: String?

    let updates: UpdateViewModel
    let templatesDirectoryURL: URL

    @ObservationIgnored private let configStore: KontextConfigStore
    @ObservationIgnored private let tokenStore: any IPCTokenManaging
    @ObservationIgnored private let vsCodeLocator: any VSCodeLocating
    @ObservationIgnored private let extensionManager: any FinderExtensionManaging
    @ObservationIgnored private let loginItem: LoginItemController
    @ObservationIgnored private let notifications: any NotificationPosting
    @ObservationIgnored private let workspaceOpener: any WorkspaceOpening
    @ObservationIgnored private let appBundleURL: URL
    @ObservationIgnored private let currentVersion: String
    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private let fileManager: FileManager
    @ObservationIgnored private var extensionStatusRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var extensionReloadTask: Task<Void, Never>?
    @ObservationIgnored private var extensionStatusGeneration: UInt64 = 0
    @ObservationIgnored private var extensionRegistrationGeneration: UInt64 = 0
    @ObservationIgnored private var hasAutomaticExtensionRegistrationFailure = false

    init(
        configStore: KontextConfigStore = KontextConfigStore(
            fileURL: KontextConstants.configFileURL(in: KontextConstants.hostSupportDirectoryURL())
        ),
        tokenStore: any IPCTokenManaging = IPCTokenStore(
            fileURL: KontextConstants.ipcTokenFileURL(in: KontextConstants.hostSupportDirectoryURL())
        ),
        vsCodeLocator: any VSCodeLocating = VSCodeLocator(),
        extensionManager: any FinderExtensionManaging = FinderExtensionManager(),
        loginItem: LoginItemController = LoginItemController(),
        updates: UpdateViewModel = UpdateViewModel(),
        notifications: any NotificationPosting = DistributedNotificationPoster(),
        workspaceOpener: any WorkspaceOpening = SystemWorkspaceOpener(),
        appBundleURL: URL = Bundle.main.bundleURL,
        currentVersion: String = AppMetadata.canonicalVersion,
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(
            in: KontextConstants.hostSupportDirectoryURL()
        ),
        bundle: Bundle = .main,
        fileManager: FileManager = .default,
        refreshStatusOnInit: Bool = true
    ) {
        self.configStore = configStore
        self.tokenStore = tokenStore
        self.vsCodeLocator = vsCodeLocator
        self.extensionManager = extensionManager
        self.loginItem = loginItem
        self.updates = updates
        self.notifications = notifications
        self.workspaceOpener = workspaceOpener
        self.appBundleURL = appBundleURL
        self.currentVersion = currentVersion
        self.templatesDirectoryURL = templatesDirectoryURL
        self.bundle = bundle
        self.fileManager = fileManager

        let initialConfig = configStore.loadCached()
        self.actions = initialConfig.actions
        self.isVSCodeInstalled = refreshStatusOnInit && vsCodeLocator.isInstalled
        self.extensionStatus = .unknown
        self.loginItemStatus = refreshStatusOnInit ? loginItem.status : .disabled
        if initialConfig.hasUnsupportedNewerSchemaVersion {
            configErrorMessage = unsupportedSchemaErrorMessage()
        }
        if refreshStatusOnInit {
            refreshExtensionStatus()
        }
    }

    // MARK: - Display state

    var launchAtLogin: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval
    }

    var loginItemRequiresApproval: Bool {
        loginItemStatus == .requiresApproval
    }

    var canCheckForUpdates: Bool {
        updates.canCheck
    }

    var updateStatusMessage: String? {
        switch updates.state {
        case .preparing, .idle:
            return nil
        case .checking:
            return localized("settings.updates.checking", fallback: "Checking for updates…")
        case .upToDate:
            return localized("settings.updates.upToDate", fallback: "Latest version installed")
        case let .available(version):
            return String(
                format: localized("settings.updates.available", fallback: "Version %@ is available"),
                version
            )
        case let .failed(message):
            return message
        }
    }

    var extensionStatusText: String {
        switch extensionStatus {
        case .enabled:
            return localized("settings.extension.status.enabled", fallback: "Enabled")
        case .disabled:
            return localized("settings.extension.status.disabled", fallback: "Disabled")
        case .notRegistered:
            return localized("settings.extension.status.notRegistered", fallback: "Not registered")
        case .unknown:
            return localized("settings.extension.status.unknown", fallback: "Unknown")
        }
    }

    // MARK: - Actions

    enum ReorderDirection {
        case up
        case down
    }

    func actionTitle(for id: ActionID) -> String {
        let fallback = Self.fallbackTitle(for: id)
        guard let descriptor = KontextAction.descriptor(for: id) else {
            return fallback
        }
        return localized(descriptor.localizationKey, fallback: fallback)
    }

    func reorderAccessibilityLabel(for id: ActionID, direction: ReorderDirection) -> String {
        let title = actionTitle(for: id)
        let format: String
        switch direction {
        case .up:
            format = localized("settings.actions.moveUpAccessibility", fallback: "Move %@ up")
        case .down:
            format = localized("settings.actions.moveDownAccessibility", fallback: "Move %@ down")
        }
        return String(format: format, title)
    }

    func actionPositionAccessibilityValue(for id: ActionID) -> String {
        guard let index = actions.firstIndex(where: { $0.id == id }) else {
            return ""
        }
        return String(
            format: localized("settings.actions.positionAccessibility", fallback: "Position %d of %d"),
            Int32(index + 1),
            Int32(actions.count)
        )
    }

    func isEnabled(_ id: ActionID) -> Bool {
        actions.first { $0.id == id }?.isEnabled ?? false
    }

    func canMoveUp(_ id: ActionID) -> Bool {
        guard let index = actions.firstIndex(where: { $0.id == id }) else {
            return false
        }
        return index > actions.startIndex
    }

    func canMoveDown(_ id: ActionID) -> Bool {
        guard let index = actions.firstIndex(where: { $0.id == id }) else {
            return false
        }
        return index < actions.index(before: actions.endIndex)
    }

    func setEnabled(_ enabled: Bool, for id: ActionID) {
        guard let index = actions.firstIndex(where: { $0.id == id }),
              actions[index].isEnabled != enabled else {
            return
        }
        var updated = actions
        updated[index].isEnabled = enabled
        persist(updated)
    }

    func moveActionUp(_ id: ActionID) {
        moveAction(id, by: -1)
    }

    func moveActionDown(_ id: ActionID) {
        moveAction(id, by: 1)
    }

    private func moveAction(_ id: ActionID, by offset: Int) {
        guard let index = actions.firstIndex(where: { $0.id == id }) else {
            return
        }
        let destination = index + offset
        guard actions.indices.contains(destination) else {
            return
        }
        var updated = actions
        updated.swapAt(index, destination)
        persist(updated)
    }

    private func persist(_ updated: [ActionEntry]) {
        let config = KontextConfig(actions: updated)
        do {
            try configStore.save(config)
            actions = updated
            configErrorMessage = nil
            notifications.postConfigChanged()
        } catch KontextConfigStoreError.unsupportedNewerSchemaVersion {
            configErrorMessage = unsupportedSchemaErrorMessage()
        } catch {
            configErrorMessage = localized("settings.actions.saveError", fallback: "Couldn't save settings.")
        }
    }

    func recordActionOutcome(_ outcome: ActionExecutionOutcome) {
        switch outcome {
        case .ignored:
            return
        case .succeeded:
            actionErrorMessage = nil
        case let .failed(failure):
            actionErrorMessage = message(for: failure)
        }
    }

    private func message(for failure: ActionExecutionFailure) -> String {
        switch failure {
        case .vsCodeNotInstalled:
            return localized(
                "settings.actions.error.vsCodeNotInstalled",
                fallback: "Couldn't open in VS Code because the app isn't installed."
            )
        case .vsCodeLaunchFailed:
            return localized(
                "settings.actions.error.vsCodeLaunchFailed",
                fallback: "Couldn't launch VS Code."
            )
        case .targetUnavailable:
            return localized(
                "settings.actions.error.targetUnavailable",
                fallback: "The selected item is no longer available."
            )
        case .destinationUnavailable:
            return localized(
                "settings.actions.error.destinationUnavailable",
                fallback: "Couldn't create the file because the destination folder is unavailable."
            )
        case .templateNotFound:
            return localized(
                "settings.actions.error.templateNotFound",
                fallback: "Couldn't create the file because the selected template wasn't found."
            )
        case .fileCreationFailed:
            return localized(
                "settings.actions.error.fileCreationFailed",
                fallback: "Couldn't create the file in the selected folder."
            )
        }
    }

    // MARK: - Refresh

    func refresh() {
        refreshConfig()
        refreshVSCodeStatus()
        refreshExtensionStatus()
        refreshLoginItemStatus()
    }

    func refreshConfig() {
        configStore.invalidateCacheStamp()
        let config = configStore.loadCached()
        if actions != config.actions {
            actions = config.actions
        }
        configErrorMessage = config.hasUnsupportedNewerSchemaVersion
            ? unsupportedSchemaErrorMessage()
            : nil
    }

    private func unsupportedSchemaErrorMessage() -> String {
        localized(
            "settings.actions.unsupportedSchemaError",
            fallback: "Settings were created by a newer version of Kontext. Saving is disabled in this version to avoid overwriting them."
        )
    }

    func refreshVSCodeStatus() {
        let installed = vsCodeLocator.isInstalled
        if isVSCodeInstalled != installed {
            isVSCodeInstalled = installed
        }
    }

    @discardableResult
    func refreshExtensionStatus(forceNewProbe: Bool = false) -> Task<Void, Never> {
        if let reloadTask = extensionReloadTask {
            return reloadTask
        }
        if let refreshTask = extensionStatusRefreshTask {
            guard forceNewProbe else { return refreshTask }
            refreshTask.cancel()
            extensionStatusRefreshTask = nil
        }
        extensionStatusGeneration &+= 1
        let generation = extensionStatusGeneration
        let manager = extensionManager
        let task = Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                manager.currentStatus()
            }.value
            guard let self else {
                return
            }
            if self.extensionStatusGeneration == generation {
                self.extensionStatusRefreshTask = nil
                if !Task.isCancelled {
                    if self.extensionStatus != status {
                        self.extensionStatus = status
                    }
                    if status == .enabled {
                        self.hasAutomaticExtensionRegistrationFailure = false
                        self.extensionErrorMessage = nil
                    }
                }
            }
        }
        extensionStatusRefreshTask = task
        return task
    }

    func waitForExtensionStatusRefresh() async {
        await extensionReloadTask?.value
        await extensionStatusRefreshTask?.value
    }

    func refreshLoginItemStatus() {
        let status = loginItem.status
        if loginItemStatus != status {
            loginItemStatus = status
        }
    }

    // MARK: - Startup preparation

    @discardableResult
    func prepareIPCToken() -> Bool {
        do {
            _ = try tokenStore.ensureToken()
            ipcTokenErrorMessage = nil
            return true
        } catch {
            ipcTokenErrorMessage = localized(
                "settings.startup.ipcTokenError",
                fallback: "Couldn't prepare the connection between Finder and Kontext. Copy Path still works, but Open in VS Code and New File are unavailable. Retry or restart Kontext."
            )
            return false
        }
    }

    func retryIPCTokenPreparation() {
        _ = prepareIPCToken()
    }

    func beginAutomaticExtensionRegistration() -> UInt64 {
        extensionRegistrationGeneration
    }

    @discardableResult
    func reportAutomaticExtensionRegistrationResult(succeeded: Bool, token: UInt64) -> Bool {
        guard token == extensionRegistrationGeneration else {
            return false
        }
        if succeeded {
            clearAutomaticExtensionRegistrationFailure()
        } else {
            reportAutomaticExtensionRegistrationFailure()
        }
        return true
    }

    func reportAutomaticExtensionRegistrationFailure() {
        hasAutomaticExtensionRegistrationFailure = true
        extensionErrorMessage = localized(
            "settings.extension.autoRegistrationFailed",
            fallback: "Couldn't automatically register the Finder extension at launch. Click Reload or enable Kontext in System Settings."
        )
    }

    func clearAutomaticExtensionRegistrationFailure() {
        guard hasAutomaticExtensionRegistrationFailure else {
            return
        }
        hasAutomaticExtensionRegistrationFailure = false
        extensionErrorMessage = nil
    }

    // MARK: - Finder extension

    func reloadExtension() {
        if extensionReloadTask != nil {
            return
        }
        hasAutomaticExtensionRegistrationFailure = false
        extensionErrorMessage = nil
        extensionRegistrationGeneration &+= 1
        extensionStatusRefreshTask?.cancel()
        extensionStatusRefreshTask = nil
        extensionStatusGeneration &+= 1
        let generation = extensionStatusGeneration
        isReloadingExtension = true
        let manager = extensionManager
        let bundleURL = appBundleURL
        let version = currentVersion
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (Bool, FinderExtensionManager.Status) in
                let didFail: Bool
                do {
                    try manager.registerAndEnable(appBundleURL: bundleURL)
                    manager.recordSuccessfulRegistration(currentVersion: version, appBundleURL: bundleURL)
                    didFail = false
                } catch {
                    didFail = true
                }
                return (didFail, manager.currentStatus())
            }.value
            guard let self else {
                return
            }
            self.extensionReloadTask = nil
            self.isReloadingExtension = false
            guard self.extensionStatusGeneration == generation else {
                return
            }
            if self.extensionStatus != result.1 {
                self.extensionStatus = result.1
            }
            if result.1 == .enabled || !result.0 {
                self.hasAutomaticExtensionRegistrationFailure = false
                self.extensionErrorMessage = nil
            } else {
                self.extensionErrorMessage = self.extensionRegistrationErrorMessage()
            }
        }
        extensionReloadTask = task
    }

    func openExtensionSettings() {
        extensionManager.openExtensionSettings()
    }

    // MARK: - General

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemErrorMessage = nil
        do {
            try loginItem.setEnabled(enabled)
        } catch {
            loginItemErrorMessage = loginItemErrorMessage(for: error, enabling: enabled)
        }
        refreshLoginItemStatus()
    }

    func openLoginItemSettings() {
        loginItem.openSystemSettings()
    }

    func openTemplatesFolder() {
        do {
            try fileManager.createDirectory(
                at: templatesDirectoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            templatesErrorMessage = templatesOpenErrorMessage
            return
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: templatesDirectoryURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            templatesErrorMessage = templatesOpenErrorMessage
            return
        }

        if workspaceOpener.open(templatesDirectoryURL) {
            templatesErrorMessage = nil
        } else {
            templatesErrorMessage = templatesOpenErrorMessage
        }
    }

    private var templatesOpenErrorMessage: String {
        localized("settings.templates.openError", fallback: "Couldn't open the Templates folder.")
    }

    // MARK: - Updates

    func checkForUpdates() {
        updates.checkForUpdates()
    }

    private func extensionRegistrationErrorMessage() -> String {
        localized(
            "finderExtension.error.registrationFailed",
            fallback: "Couldn't register the Finder extension."
        )
    }

    private func loginItemErrorMessage(for error: Error, enabling: Bool) -> String {
        switch error as? LoginItemError {
        case .applicationMustBeInstalled:
            return localized(
                "loginItem.error.applicationMustBeInstalled",
                fallback: "Move Kontext to the Applications folder and open it from there."
            )
        case .foreignLaunchAgent:
            return localized(
                "loginItem.error.foreignLaunchAgent",
                fallback: "The login item file is already owned by another application."
            )
        case nil:
            if enabling {
                return localized(
                    "loginItem.error.enableFailed",
                    fallback: "Couldn't enable launch at login."
                )
            }
            return localized(
                "loginItem.error.disableFailed",
                fallback: "Couldn't disable launch at login."
            )
        }
    }

    private func localized(_ key: String, fallback: String) -> String {
        KontextLocalization.localized(key, bundle: bundle, value: fallback)
    }

    private static func fallbackTitle(for id: ActionID) -> String {
        switch id {
        case .copyPath:
            "Copy Path"
        case .openInVSCode:
            "Open in VS Code"
        case .createFile:
            "New File"
        }
    }
}
