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
    private let extensionManager: FinderExtensionManager
    private let executor: ActionExecutor
    private let earlyURLInterceptor: EarlyURLInterceptor

    let updates: UpdateViewModel
    let settings: SettingsViewModel

    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var updater: (any UpdateStarting)?
    private var updaterStartup: Task<Void, Never>?
    private var isTerminating = false

    override convenience init() {
        self.init(
            tokenStore: IPCTokenStore(),
            configStore: KontextConfigStore(),
            extensionManager: FinderExtensionManager(),
            loginItem: LoginItemController(),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            earlyURLInterceptor: .shared
        )
    }

    init(
        tokenStore: IPCTokenStore,
        configStore: KontextConfigStore,
        extensionManager: FinderExtensionManager,
        loginItem: LoginItemController,
        updates: UpdateViewModel,
        executor: ActionExecutor,
        earlyURLInterceptor: EarlyURLInterceptor = .shared
    ) {
        self.tokenStore = tokenStore
        self.extensionManager = extensionManager
        self.executor = executor
        self.earlyURLInterceptor = earlyURLInterceptor
        self.updates = updates
        self.settings = SettingsViewModel(
            configStore: configStore,
            vsCodeLocator: VSCodeLocator(),
            extensionManager: extensionManager,
            loginItem: loginItem,
            updates: updates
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

        SingleInstanceGate.shared.onActivationRequest = { [weak self] in
            self?.activateFromAnotherInstance()
        }
        SingleInstanceGate.shared.onForwardedURL = { [weak self] url in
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
            at: KontextConstants.templatesDirectoryURL(),
            withIntermediateDirectories: true
        )
    }

    private func scheduleUpdaterStartup() {
        guard !isTerminating, updater == nil, updaterStartup == nil else {
            return
        }
        guard Self.isUpdaterConfigured(info: Bundle.main.infoDictionary ?? [:]) else {
            // Unbundled development builds have no feed or key configured.
            return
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

        let settingsItem = NSMenuItem(
            title: Self.localized("menu.settings", fallback: "Settings…"),
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: Self.localized("menu.quit", fallback: "Quit"),
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        return mainMenu
    }

    private func configureMainMenu() {
        NSApplication.shared.mainMenu = makeMainMenu()
    }

    static func isUpdaterConfigured(info: [String: Any]) -> Bool {
        guard let feedURL = info["SUFeedURL"] as? String, !feedURL.isEmpty,
              let publicKey = info["SUPublicEDKey"] as? String, !publicKey.isEmpty else {
            return false
        }
        return true
    }

    private func registerExtensionIfNeeded() {
        let appexURL = Bundle.main.bundleURL.appendingPathComponent(
            FinderExtensionManager.appExtensionRelativePath,
            isDirectory: true
        )
        defer { settings.refreshExtensionStatus() }
        guard FileManager.default.fileExists(atPath: appexURL.path) else {
            return
        }
        do {
            try extensionManager.ensureRegisteredIfNeeded(
                currentVersion: AppMetadata.canonicalVersion,
                appBundleURL: Bundle.main.bundleURL,
                environment: ProcessInfo.processInfo.environment
            )
        } catch {
            // Registration problems are surfaced in Settings; launch continues.
        }
    }

    // MARK: - Popover

    private func configurePopover() {
        // The popover draws fixed light surfaces, so its controls must resolve
        // native colors against Aqua even when the system uses Dark Mode.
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
        button.toolTip = Self.localized("menuBar.tooltip", fallback: "Kontext — Finder actions")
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

        let settingsItem = NSMenuItem(
            title: Self.localized("menu.settings", fallback: "Settings…"),
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: Self.localized("menu.quit", fallback: "Quit"),
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func quitFromMenu() {
        quit()
    }

    // MARK: - Incoming URLs

    func handleIncomingURL(_ url: URL) {
        guard let token = tokenStore.readToken(),
              let command = try? ActionURLCodec.decode(url, expectedToken: token) else {
            return
        }
        let executor = self.executor
        Task {
            await executor.execute(command)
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

    private static func localized(_ key: String, fallback: String) -> String {
        KontextLocalization.localized(key, bundle: .main, value: fallback)
    }
}
