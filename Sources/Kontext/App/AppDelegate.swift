import AppKit
import Foundation
import KontextCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    enum StatusItemClickAction: Equatable {
        case togglePopover
        case showContextMenu
    }

    private let tokenStore: IPCTokenStore
    private let tokenReader: () -> String?
    private let extensionManager: FinderExtensionManager
    private let executor: ActionExecutor
    private let earlyURLInterceptor: EarlyURLInterceptor
    private let singleInstanceGate: SingleInstanceGate
    private let templatesDirectoryURL: URL

    let updates: UpdateViewModel
    let settings: SettingsViewModel

    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var updater: SparkleUpdaterService?
    private var updaterStartup: Task<Void, Never>?
    private var extensionRegistrationTask: Task<Void, Never>?
    private var incomingCommandTasks: [UUID: Task<Void, Never>] = [:]
    private var isTerminating = false

    override convenience init() {
        self.init(
            tokenStore: IPCTokenStore(),
            configStore: KontextConfigStore(),
            extensionManager: FinderExtensionManager(),
            loginItem: LoginItemController(),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            earlyURLInterceptor: .shared,
            singleInstanceGate: .shared,
            vsCodeLocator: VSCodeLocator(),
            notifications: DistributedNotificationPoster(),
            workspaceOpener: SystemWorkspaceOpener(),
            templatesDirectoryURL: KontextConstants.templatesDirectoryURL()
        )
    }

    init(
        tokenStore: IPCTokenStore,
        configStore: KontextConfigStore,
        extensionManager: FinderExtensionManager,
        loginItem: LoginItemController,
        updates: UpdateViewModel,
        executor: ActionExecutor,
        earlyURLInterceptor: EarlyURLInterceptor = .shared,
        singleInstanceGate: SingleInstanceGate = .shared,
        vsCodeLocator: any VSCodeLocating = VSCodeLocator(),
        notifications: any NotificationPosting = DistributedNotificationPoster(),
        workspaceOpener: any WorkspaceOpening = SystemWorkspaceOpener(),
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(),
        tokenReader: (() -> String?)? = nil
    ) {
        self.tokenStore = tokenStore
        self.tokenReader = tokenReader ?? { tokenStore.readToken() }
        self.extensionManager = extensionManager
        self.executor = executor
        self.earlyURLInterceptor = earlyURLInterceptor
        self.singleInstanceGate = singleInstanceGate
        self.templatesDirectoryURL = templatesDirectoryURL
        self.updates = updates
        self.settings = SettingsViewModel(
            configStore: configStore,
            vsCodeLocator: vsCodeLocator,
            extensionManager: extensionManager,
            loginItem: loginItem,
            updates: updates,
            notifications: notifications,
            workspaceOpener: workspaceOpener,
            templatesDirectoryURL: templatesDirectoryURL,
            refreshExtensionOnInit: false
        )
        super.init()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        prepareSupportDirectory()
        configureMainMenu()
        configurePopover()
        configureStatusItem()
        scheduleUpdaterStartup()
        registerExtensionIfNeeded()
        attachIncomingURLHandlers()
    }

    func attachIncomingURLHandlers() {
        singleInstanceGate.onActivationRequest = { [weak self] in
            self?.activateFromAnotherInstance()
        }
        singleInstanceGate.onForwardedURL = { [weak self] url in
            self?.handleIncomingURL(url)
        }

        let bufferedURLs = earlyURLInterceptor.installObserver { [weak self] url in
            Self.dispatchToMain {
                self?.handleIncomingURL(url)
            }
        }
        for url in bufferedURLs {
            handleIncomingURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = notification
        cancelUpdaterStartup()
        extensionRegistrationTask?.cancel()
        extensionRegistrationTask = nil
        popover.performClose(nil)
        statusItem = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        _ = sender
        return false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        _ = sender
        _ = flag
        showPopover()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        _ = application
        for url in urls {
            handleIncomingURL(url)
        }
    }

    // MARK: - Setup

    private func prepareSupportDirectory() {
        _ = try? tokenStore.ensureToken()
        try? FileManager.default.createDirectory(
            at: templatesDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    enum UpdaterConfigurationStatus: Equatable {
        case unconfigured
        case valid
        case invalid
    }

    func scheduleUpdaterStartup(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        guard !isTerminating, updater == nil, updaterStartup == nil else {
            return
        }
        switch Self.updaterConfigurationStatus(info: info) {
        case .unconfigured:
            return
        case .invalid:
            updates.startupFailed()
            return
        case .valid:
            break
        }
        updates.beginPreparing()
        updaterStartup = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, !self.isTerminating else {
                return
            }
            self.updaterStartup = nil
            let service = SparkleUpdaterService { [weak self] report in
                guard let self, !self.isTerminating else { return }
                self.updates.handle(report)
            }
            do {
                try service.start()
                self.updater = service
                self.updates.attach(service)
            } catch {
                self.updates.startupFailed()
            }
        }
    }

    private func cancelUpdaterStartup() {
        isTerminating = true
        updaterStartup?.cancel()
        updaterStartup = nil
    }

    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Kontext")
        appendStandardMenuItems(to: appMenu)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        return mainMenu
    }

    private func configureMainMenu() {
        NSApplication.shared.mainMenu = makeMainMenu()
    }

    static func updaterConfigurationStatus(info: [String: Any]) -> UpdaterConfigurationStatus {
        let rawFeedURL = info["SUFeedURL"]
        let rawPublicKey = info["SUPublicEDKey"]

        if rawFeedURL == nil && rawPublicKey == nil {
            return .unconfigured
        }

        guard let feedURL = rawFeedURL as? String,
              let publicKey = rawPublicKey as? String,
              isValidFeedURL(feedURL),
              isValidEdDSAPublicKey(publicKey) else {
            return .invalid
        }

        return .valid
    }

    static func isUpdaterConfigured(info: [String: Any]) -> Bool {
        updaterConfigurationStatus(info: info) == .valid
    }

    private static func isValidFeedURL(_ rawValue: String) -> Bool {
        guard !rawValue.isEmpty,
              rawValue.unicodeScalars.allSatisfy({
                  !CharacterSet.whitespacesAndNewlines.contains($0) &&
                  !CharacterSet.controlCharacters.contains($0)
              }),
              let components = URLComponents(string: rawValue),
              components.url != nil,
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    private static func isValidEdDSAPublicKey(_ rawValue: String) -> Bool {
        guard let keyData = Data(base64Encoded: rawValue),
              keyData.count == 32 else {
            return false
        }
        return true
    }

    private func registerExtensionIfNeeded() {
        let bundleURL = Bundle.main.bundleURL
        let appexURL = bundleURL.appendingPathComponent(
            FinderExtensionManager.appExtensionRelativePath,
            isDirectory: true
        )
        guard FileManager.default.fileExists(atPath: appexURL.path) else {
            settings.refreshExtensionStatus()
            return
        }
        let manager = extensionManager
        let version = AppMetadata.canonicalVersion
        extensionRegistrationTask?.cancel()
        extensionRegistrationTask = Task { @MainActor [weak self] in
            await Task.detached(priority: .utility) {
                _ = try? manager.ensureRegisteredIfNeeded(
                    currentVersion: version,
                    appBundleURL: bundleURL
                )
            }.value
            guard let self, !Task.isCancelled, !self.isTerminating else {
                return
            }
            self.extensionRegistrationTask = nil
            self.settings.refreshExtensionStatus()
        }
    }

    // MARK: - Popover

    private func configurePopover() {
        popover.appearance = NSAppearance(named: .aqua)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentSize = NSSize(
            width: PopoverLayout.width,
            height: PopoverLayout.height
        )
    }

    private func installPopoverContentIfNeeded() {
        guard popover.contentViewController == nil else {
            return
        }
        let controller = NSHostingController(
            rootView: SettingsView(
                model: settings,
                onQuit: { [weak self] in
                    self?.quit()
                }
            )
        )
        controller.view.appearance = NSAppearance(named: .aqua)
        popover.contentViewController = controller
    }

    func popoverWillShow(_ notification: Notification) {
        _ = notification
        settings.refresh()
    }

    func showSettings() {
        showPopover()
    }

    func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func activateFromAnotherInstance() {
        NSApplication.shared.activate()
        showPopover()
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else {
            return
        }

        installPopoverContentIfNeeded()

        if popover.isShown {
            popover.contentViewController?.view.window?.makeKey()
            return
        }

        popover.show(
            relativeTo: button.bounds,
            of: button,
            preferredEdge: .minY
        )
        popover.contentViewController?.view.window?.makeKey()
    }

    // MARK: - Status item

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            return
        }

        let symbolName = "ellipsis.rectangle"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Kontext")
            ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: "Kontext")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = appLocalized("menuBar.tooltip", fallback: "Kontext — Finder actions")
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    static func statusItemClickAction(for event: NSEvent?) -> StatusItemClickAction {
        guard let event else {
            return .togglePopover
        }

        switch event.type {
        case .rightMouseUp:
            return .showContextMenu
        case .leftMouseUp where event.modifierFlags.contains(.control):
            return .showContextMenu
        default:
            return .togglePopover
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        _ = sender
        switch Self.statusItemClickAction(for: NSApplication.shared.currentEvent) {
        case .showContextMenu:
            showContextMenu()
        case .togglePopover:
            togglePopover()
        }
    }

    private func showContextMenu() {
        popover.performClose(nil)
        guard let statusItem, let button = statusItem.button else {
            return
        }

        let menu = makeContextMenu()
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(
            title: AppMetadata.menuHeader,
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        appendStandardMenuItems(to: menu)

        return menu
    }

    private func appendStandardMenuItems(to menu: NSMenu) {
        let settingsItem = NSMenuItem(
            title: appLocalized("menu.settings", fallback: "Settings…"),
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: appLocalized("menu.quit", fallback: "Quit"),
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func quitFromMenu() {
        quit()
    }

    // MARK: - Incoming URLs

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Task<Void, Never>? {
        guard ActionURLCodec.isWithinSizeLimit(url),
              let token = tokenReader(),
              let command = try? ActionURLCodec.decode(url, expectedToken: token) else {
            return nil
        }
        let taskID = UUID()
        let executor = self.executor
        let task = Task { [weak self] in
            let outcome = await executor.execute(command)
            if let self, !self.isTerminating {
                self.settings.recordActionOutcome(outcome)
            }
            self?.incomingCommandTasks.removeValue(forKey: taskID)
        }
        incomingCommandTasks[taskID] = task
        return task
    }

    func waitForIncomingURLCommands() async {
        while !incomingCommandTasks.isEmpty {
            let tasks = Array(incomingCommandTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    nonisolated private static func dispatchToMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                work()
            }
        } else {
            Task { @MainActor in
                work()
            }
        }
    }
}
