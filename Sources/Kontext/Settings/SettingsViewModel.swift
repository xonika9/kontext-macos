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
    func openExtensionSettings()
}

extension FinderExtensionManager: FinderExtensionManaging {}

protocol WorkspaceOpening: AnyObject {
    @discardableResult
    func open(_ url: URL) -> Bool
}

final class SystemWorkspaceOpener: WorkspaceOpening {
    @discardableResult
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
    private(set) var loginItemStatus: LoginItemController.Status
    private(set) var loginItemErrorMessage: String?
    private(set) var configErrorMessage: String?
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
    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private let fileManager: FileManager
    @ObservationIgnored private var extensionStatusRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var extensionReloadTask: Task<Void, Never>?
    @ObservationIgnored private var hasAutomaticExtensionRegistrationFailure = false

    init(
        configStore: KontextConfigStore = KontextConfigStore(),
        tokenStore: any IPCTokenManaging = IPCTokenStore(),
        vsCodeLocator: any VSCodeLocating = VSCodeLocator(),
        extensionManager: any FinderExtensionManaging = FinderExtensionManager(),
        loginItem: LoginItemController = LoginItemController(),
        updates: UpdateViewModel = UpdateViewModel(),
        notifications: any NotificationPosting = DistributedNotificationPoster(),
        workspaceOpener: any WorkspaceOpening = SystemWorkspaceOpener(),
        appBundleURL: URL = Bundle.main.bundleURL,
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(),
        bundle: Bundle = .main,
        fileManager: FileManager = .default,
        refreshExtensionOnInit: Bool = true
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
        self.templatesDirectoryURL = templatesDirectoryURL
        self.bundle = bundle
        self.fileManager = fileManager

        self.actions = configStore.loadCached().actions
        self.isVSCodeInstalled = vsCodeLocator.isInstalled
        self.extensionStatus = .unknown
        self.loginItemStatus = loginItem.status
        if refreshExtensionOnInit {
            refreshExtensionStatus()
        }
    }

    // MARK: - Display state

    var installedVersion: String {
        updates.installedVersion
    }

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
            return localized("settings.updates.upToDate", fallback: "Kontext is up to date.")
        case let .available(version):
            return String(
                format: localized("settings.updates.available", fallback: "Version %@ is available."),
                version
            )
        case let .failed(message):
            return message
        }
    }

    var updateStatusIsError: Bool {
        if case .failed = updates.state {
            return true
        }
        return false
    }

    var extensionStatusText: String {
        switch extensionStatus {
        case .enabled:
            return localized("settings.extension.status.enabled", fallback: "Enabled")
        case .disabled:
            return localized("settings.extension.status.disabled", fallback: "Disabled")
        case .notRegistered:
            return localized("settings.extension.status.notRegistered", fallback: "Not Registered")
        case .unknown:
            return localized("settings.extension.status.unknown", fallback: "Unknown")
        }
    }

    // MARK: - Actions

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
        } catch {
            configErrorMessage = localized("settings.actions.saveError", fallback: "Couldn't save settings.")
        }
    }

    // MARK: - Refresh

    func refresh() {
        refreshVSCodeStatus()
        refreshExtensionStatus()
        refreshLoginItemStatus()
    }

    func refreshVSCodeStatus() {
        let installed = vsCodeLocator.isInstalled
        if isVSCodeInstalled != installed {
            isVSCodeInstalled = installed
        }
    }

    @discardableResult
    func refreshExtensionStatus() -> Task<Void, Never> {
        if let reloadTask = extensionReloadTask {
            return reloadTask
        }
        extensionStatusRefreshTask?.cancel()
        let manager = extensionManager
        let task = Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                manager.currentStatus()
            }.value
            guard !Task.isCancelled else {
                return
            }
            if let self, self.extensionStatus != status {
                self.extensionStatus = status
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
        extensionStatusRefreshTask?.cancel()
        extensionStatusRefreshTask = nil
        let manager = extensionManager
        let bundleURL = appBundleURL
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (String?, FinderExtensionManager.Status) in
                let errorMessage: String?
                do {
                    try manager.registerAndEnable(appBundleURL: bundleURL)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
                return (errorMessage, manager.currentStatus())
            }.value
            guard let self else {
                return
            }
            self.extensionReloadTask = nil
            self.extensionErrorMessage = result.0
            if self.extensionStatus != result.1 {
                self.extensionStatus = result.1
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
            loginItemErrorMessage = error.localizedDescription
        }
        refreshLoginItemStatus()
    }

    func openLoginItemSettings() {
        loginItem.openSystemSettings()
    }

    func openTemplatesFolder() {
        try? fileManager.createDirectory(
            at: templatesDirectoryURL,
            withIntermediateDirectories: true
        )
        workspaceOpener.open(templatesDirectoryURL)
    }

    // MARK: - Updates

    func checkForUpdates() {
        updates.checkForUpdates()
    }

    private func localized(_ key: String, fallback: String) -> String {
        KontextLocalization.localized(key, bundle: bundle, value: fallback)
    }
}
