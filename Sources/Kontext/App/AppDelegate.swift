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

    private let tokenReader: () -> String?
    private let extensionManager: FinderExtensionManager
    private let executor: ActionExecutor
    private let earlyURLInterceptor: EarlyURLInterceptor
    private let singleInstanceGate: SingleInstanceGate
    private let appBundleURL: URL
    private let templatesDirectoryURL: URL
    private let currentVersion: String
    private let fileManager: FileManager
    private let terminationGracePeriod: TimeInterval
    private let replyToTermination: @MainActor (Bool) -> Void
    private let reduceMotionEnabled: @MainActor () -> Bool
    private let workspaceNotificationCenter: NotificationCenter

    let updates: UpdateViewModel
    let settings: SettingsViewModel

    let popover = NSPopover()
    private var appearanceObservation: NSKeyValueObservation?
    private var accessibilityDisplayObserver: (any NSObjectProtocol)?
    private var statusItem: NSStatusItem?
    private var updater: SparkleUpdaterService?
    private var updaterStartup: Task<Void, Never>?
    private var extensionRegistrationTask: Task<Void, Never>?
    private var incomingCommandTasks: [UUID: Task<Void, Never>] = [:]
    private var terminationGraceTimer: Timer?
    private var terminationWaitTask: Task<Void, Never>?
    private var isTerminating = false

    override convenience init() {
        let supportDirectory = KontextConstants.hostSupportDirectoryURL()
        let templatesDirectory = KontextConstants.templatesDirectoryURL(in: supportDirectory)
        self.init(
            tokenStore: IPCTokenStore(
                fileURL: KontextConstants.ipcTokenFileURL(in: supportDirectory)
            ),
            configStore: KontextConfigStore(
                fileURL: KontextConstants.configFileURL(in: supportDirectory)
            ),
            extensionManager: FinderExtensionManager(),
            loginItem: LoginItemController(),
            updates: UpdateViewModel(),
            executor: ActionExecutor(templatesDirectoryURL: templatesDirectory),
            earlyURLInterceptor: .shared,
            singleInstanceGate: .shared,
            vsCodeLocator: VSCodeLocator(),
            notifications: DistributedNotificationPoster(),
            workspaceOpener: SystemWorkspaceOpener(),
            templatesDirectoryURL: templatesDirectory
        )
    }

    init(
        tokenStore: any IPCTokenManaging,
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
        tokenReader: (() -> String?)? = nil,
        appBundleURL: URL = Bundle.main.bundleURL,
        templatesDirectoryURL: URL = KontextConstants.templatesDirectoryURL(
            in: KontextConstants.hostSupportDirectoryURL()
        ),
        currentVersion: String = AppMetadata.canonicalVersion,
        fileManager: FileManager = .default,
        terminationGracePeriod: TimeInterval = 5,
        replyToTermination: @escaping @MainActor (Bool) -> Void = {
            NSApplication.shared.reply(toApplicationShouldTerminate: $0)
        },
        reduceMotionEnabled: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.tokenReader = tokenReader ?? { tokenStore.readToken() }
        self.extensionManager = extensionManager
        self.executor = executor
        self.earlyURLInterceptor = earlyURLInterceptor
        self.singleInstanceGate = singleInstanceGate
        self.appBundleURL = appBundleURL
        self.templatesDirectoryURL = templatesDirectoryURL
        self.currentVersion = currentVersion
        self.fileManager = fileManager
        self.terminationGracePeriod = terminationGracePeriod
        self.replyToTermination = replyToTermination
        self.reduceMotionEnabled = reduceMotionEnabled
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.updates = updates
        self.settings = SettingsViewModel(
            configStore: configStore,
            tokenStore: tokenStore,
            vsCodeLocator: vsCodeLocator,
            extensionManager: extensionManager,
            loginItem: loginItem,
            updates: updates,
            notifications: notifications,
            workspaceOpener: workspaceOpener,
            appBundleURL: appBundleURL,
            currentVersion: currentVersion,
            templatesDirectoryURL: templatesDirectoryURL,
            fileManager: fileManager,
            refreshStatusOnInit: false
        )
        super.init()
    }

    isolated deinit {
        removePopoverObservers()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        prepareSupportDirectory()
        settings.refreshLoginItemStatus()
        configureMainMenu()
        configurePopover()
        configureStatusItem()
        scheduleUpdaterStartup()
        registerExtensionIfNeeded()
        attachIncomingURLHandlers()
    }

    func attachIncomingURLHandlers() {
        guard !isTerminating else {
            return
        }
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

    private func detachIncomingURLHandlers() {
        singleInstanceGate.onActivationRequest = nil
        singleInstanceGate.onForwardedURL = nil
        earlyURLInterceptor.removeObserver()
    }

    /// Lets running commands finish so quitting never leaves a half-copied template behind.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _ = sender
        isTerminating = true
        guard terminationGraceTimer == nil else {
            return .terminateLater
        }
        guard !incomingCommandTasks.isEmpty else {
            return .terminateNow
        }

        // A run loop timer instead of `Task.sleep`: when `terminate` is called from a main-queue
        // block, the nested termination loop does not drain the main queue, so tasks cannot resume.
        let timer = Timer(timeInterval: terminationGracePeriod, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelIncomingCommandTasks()
                self?.finishDeferredTermination()
            }
        }
        terminationGraceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)

        terminationWaitTask = Task { [weak self] in
            await self?.waitForIncomingURLCommands()
            self?.finishDeferredTermination()
        }
        return .terminateLater
    }

    private func cancelIncomingCommandTasks() {
        for task in incomingCommandTasks.values {
            task.cancel()
        }
    }

    private func finishDeferredTermination() {
        guard let timer = terminationGraceTimer else {
            return
        }
        timer.invalidate()
        terminationGraceTimer = nil
        terminationWaitTask = nil
        replyToTermination(true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = notification
        cancelUpdaterStartup()
        extensionRegistrationTask?.cancel()
        extensionRegistrationTask = nil
        terminationGraceTimer?.invalidate()
        terminationGraceTimer = nil
        terminationWaitTask?.cancel()
        terminationWaitTask = nil
        cancelIncomingCommandTasks()
        incomingCommandTasks.removeAll()
        detachIncomingURLHandlers()
        removePopoverObservers()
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

    func prepareSupportDirectory() {
        _ = settings.prepareIPCToken()
        try? fileManager.createDirectory(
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

    @discardableResult
    func registerExtensionIfNeeded() -> Task<Void, Never>? {
        let bundleURL = appBundleURL
        let appexURL = FinderExtensionManager.appExtensionURL(in: bundleURL)
        guard fileManager.fileExists(atPath: appexURL.path) else {
            settings.refreshExtensionStatus()
            return nil
        }
        let manager = extensionManager
        let version = currentVersion
        extensionRegistrationTask?.cancel()
        let registrationToken = settings.beginAutomaticExtensionRegistration()
        let task = Task { @MainActor [weak self] in
            let registrationSucceeded = await Task.detached(priority: .utility) { () -> Bool in
                do {
                    _ = try manager.ensureRegisteredIfNeeded(
                        currentVersion: version,
                        appBundleURL: bundleURL
                    )
                    return true
                } catch {
                    return false
                }
            }.value
            guard let self, !Task.isCancelled, !self.isTerminating else {
                return
            }
            self.extensionRegistrationTask = nil
            if self.settings.reportAutomaticExtensionRegistrationResult(
                succeeded: registrationSucceeded,
                token: registrationToken
            ) {
                self.settings.refreshExtensionStatus(forceNewProbe: true)
            }
        }
        extensionRegistrationTask = task
        return task
    }

    // MARK: - Popover

    func configurePopover() {
        removePopoverObservers()
        // Without this a popover inherits the menu bar appearance, which follows the
        // wallpaper instead of the system theme.
        appearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.initial]
        ) { [weak self] application, _ in
            MainActor.assumeIsolated {
                self?.popover.appearance = application.effectiveAppearance
            }
        }
        accessibilityDisplayObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Self.dispatchToMain {
                self?.updatePopoverMotionPreference()
            }
        }
        popover.behavior = .transient
        updatePopoverMotionPreference()
        popover.delegate = self
        popover.contentSize = NSSize(
            width: PopoverLayout.width,
            height: PopoverLayout.height
        )
    }

    private func updatePopoverMotionPreference() {
        popover.animates = !reduceMotionEnabled()
    }

    private func removePopoverObservers() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let accessibilityDisplayObserver {
            workspaceNotificationCenter.removeObserver(accessibilityDisplayObserver)
            self.accessibilityDisplayObserver = nil
        }
    }

    func installPopoverContentIfNeeded() {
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
        popover.contentViewController = controller
    }

    func popoverWillShow(_ notification: Notification) {
        _ = notification
        settings.refresh()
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
        updatePopoverMotionPreference()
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
        showPopover()
    }

    @objc private func quitFromMenu() {
        quit()
    }

    // MARK: - Incoming URLs

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Task<Void, Never>? {
        guard !isTerminating,
              terminationGraceTimer == nil,
              ActionURLCodec.isWithinSizeLimit(url),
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
