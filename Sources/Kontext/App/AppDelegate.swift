import AppKit
import Foundation
import KontextCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let tokenStore: IPCTokenStore
    private let extensionManager: FinderExtensionManager
    private let executor: ActionExecutor
    private let earlyURLInterceptor: EarlyURLInterceptor

    let updates: UpdateViewModel
    let settings: SettingsViewModel

    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var updater: (any UpdateStarting)?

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
        configureStatusItem()
        startUpdater()
        registerExtensionIfNeeded()

        SingleInstanceGate.shared.onActivationRequest = { [weak self] in
            self?.showSettings()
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
        showSettings()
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

    private func startUpdater() {
        guard Self.isUpdaterConfigured(info: Bundle.main.infoDictionary ?? [:]) else {
            // Unbundled development builds have no feed or key configured.
            return
        }
        updates.beginPreparing()
        let service = SparkleUpdaterService { [weak self] report in
            self?.updates.handle(report)
        }
        do {
            try service.start()
            updater = service
            updates.attach(service)
        } catch {
            updates.startupFailed()
        }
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

    // MARK: - Status item

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            return
        }

        let symbolName = "ellipsis.rectangle"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = Self.localized("menuBar.tooltip", fallback: "Kontext — Finder actions")

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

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

        let statusItem = NSMenuItem(
            title: extensionStatusMenuTitle(),
            action: nil,
            keyEquivalent: ""
        )
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        let reloadItem = NSMenuItem(
            title: Self.localized("menu.extension.enable", fallback: "Enable / Reload Finder Extension"),
            action: #selector(enableExtensionFromMenu),
            keyEquivalent: ""
        )
        reloadItem.target = self
        menu.addItem(reloadItem)

        let updatesItem = NSMenuItem(
            title: Self.localized("menu.checkForUpdates", fallback: "Check for Updates…"),
            action: #selector(checkForUpdatesFromMenu),
            keyEquivalent: ""
        )
        updatesItem.target = self
        updatesItem.isEnabled = updates.canCheck
        menu.addItem(updatesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: Self.localized("menu.quit", fallback: "Quit Kontext"),
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        let refreshTask = settings.refreshExtensionStatus()
        Task { @MainActor [weak self, weak statusItem] in
            await refreshTask.value
            guard let self, let statusItem else {
                return
            }
            statusItem.title = self.extensionStatusMenuTitle()
        }
    }

    private func extensionStatusMenuTitle() -> String {
        switch settings.extensionStatus {
        case .enabled:
            return Self.localized("menu.extension.status.enabled", fallback: "Finder Extension: Enabled")
        case .disabled:
            return Self.localized("menu.extension.status.disabled", fallback: "Finder Extension: Disabled")
        case .notRegistered:
            return Self.localized("menu.extension.status.notRegistered", fallback: "Finder Extension: Not Registered")
        case .unknown:
            return Self.localized("menu.extension.status.unknown", fallback: "Finder Extension: Unknown")
        }
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func enableExtensionFromMenu() {
        settings.reloadExtension()
    }

    @objc private func checkForUpdatesFromMenu() {
        settings.checkForUpdates()
        NSApplication.shared.activate()
    }

    @objc private func quitFromMenu() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Settings window

    func showSettings() {
        let window = settingsWindow ?? makeSettingsWindow()
        settings.refresh()
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeSettingsWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(model: settings))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.localized("settings.window.title", fallback: "Kontext Settings")
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 520, height: 560))
        window.center()
        settingsWindow = window
        return window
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
