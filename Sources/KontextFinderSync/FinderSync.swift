import AppKit
import FinderSync
import Foundation
import KontextCore

@objc(KontextFinderSync)
final class KontextFinderSync: FIFinderSync, @unchecked Sendable {
    private enum DirectoryStamp: Equatable {
        case missing
        case present(modificationDate: Date?, inode: UInt64)
    }

    private static let templateSymbolName = "doc.text"
    private static let toolbarSymbolName = "ellipsis.rectangle"
    private static let toolbarFallbackSymbolName = "doc.on.clipboard"

    // FIFinderSync instantiates and invokes extensions on XPC queues rather than
    // the main queue, so guard mutable state with a lock instead of @MainActor.
    private let stateLock = NSLock()
    private let configStore = KontextConfigStore()
    private let menuContextStore = FinderMenuContextStore()
    private var cachedTemplatesStamp: DirectoryStamp?
    private var cachedTemplates: [FileTemplate] = []
    private var cachedVSCodeIconPath: String?
    private var cachedVSCodeIcon: NSImage?
    private var configObserver: NSObjectProtocol?

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/", isDirectory: true)]

        configObserver = DistributedNotificationCenter.default().addObserver(
            forName: KontextConstants.configChangedNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.invalidateCachedState()
        }
    }

    deinit {
        if let configObserver {
            DistributedNotificationCenter.default().removeObserver(configObserver)
        }
    }

    private func invalidateCachedState() {
        configStore.invalidateCacheStamp()
        stateLock.withLock {
            cachedTemplatesStamp = nil
            cachedTemplates = []
            cachedVSCodeIconPath = nil
            cachedVSCodeIcon = nil
        }
    }

    // MARK: - Toolbar item

    override var toolbarItemName: String {
        localized("toolbar.name")
    }

    override var toolbarItemToolTip: String {
        localized("toolbar.tooltip")
    }

    override var toolbarItemImage: NSImage {
        let image = NSImage(systemSymbolName: Self.toolbarSymbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: Self.toolbarFallbackSymbolName, accessibilityDescription: nil)
            ?? NSImage()
        image.isTemplate = true
        return image
    }

    // MARK: - Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard let mappedKind = Self.mapMenuKind(menuKind) else {
            return nil
        }

        let config = configStore.loadCached()
        let createFileEnabled = config.actions.contains { entry in
            entry.id == .createFile && entry.isEnabled
        }
        let templates = createFileEnabled ? loadCachedTemplates() : []
        let openInVSCodeEnabled = config.actions.contains { entry in
            entry.id == .openInVSCode && entry.isEnabled
        }
        let vsCodeAppURL = openInVSCodeEnabled ? Self.vsCodeApplicationURL() : nil

        let visibleActions: [(ActionEntry, ActionDescriptor)] = config.actions.compactMap { entry in
            guard entry.isEnabled,
                  let descriptor = KontextAction.descriptor(for: entry.id),
                  descriptor.supportedContexts.contains(mappedKind) else {
                return nil
            }
            switch entry.id {
            case .copyPath:
                return (entry, descriptor)
            case .openInVSCode:
                return vsCodeAppURL != nil ? (entry, descriptor) : nil
            case .createFile:
                return !templates.isEmpty ? (entry, descriptor) : nil
            }
        }

        guard !visibleActions.isEmpty,
              let registration = menuContextStore.registerMenu(
                menuKind: mappedKind,
                templateIDs: createFileEnabled ? templates.map(\.id) : []
              ) else {
            return nil
        }

        let bundle = Bundle(for: KontextFinderSync.self)
        let menu = NSMenu(title: "Kontext")

        for (entry, descriptor) in visibleActions {
            switch entry.id {
            case .copyPath:
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let item = makeItem(
                    title: title,
                    image: symbolImage(named: descriptor.symbolName),
                    action: #selector(copyPathAction(_:)),
                    tag: registration.copyPathTag
                )
                menu.addItem(item)

            case .openInVSCode:
                guard let appURL = vsCodeAppURL else {
                    continue
                }
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let item = makeItem(
                    title: title,
                    image: vsCodeMenuImage(for: appURL),
                    action: #selector(openInVSCodeAction(_:)),
                    tag: registration.openInVSCodeTag
                )
                menu.addItem(item)

            case .createFile:
                guard !templates.isEmpty else {
                    continue
                }
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let parentItem = makeItem(
                    title: title,
                    image: symbolImage(named: descriptor.symbolName),
                    action: nil
                )
                let submenu = NSMenu(title: title)
                let templateImage = symbolImage(named: Self.templateSymbolName)
                for (template, registeredTemplate) in zip(templates, registration.templateItems) {
                    let templateTitle = localizedTemplateTitle(template, bundle: bundle)
                    let subItem = makeItem(
                        title: templateTitle,
                        image: templateImage,
                        action: #selector(createFileAction(_:)),
                        tag: registeredTemplate.tag
                    )
                    submenu.addItem(subItem)
                }
                parentItem.submenu = submenu
                menu.addItem(parentItem)
            }
        }

        guard menu.items.isEmpty == false else {
            return nil
        }
        return menu
    }

    // MARK: - Actions

    @objc func copyPathAction(_ sender: AnyObject?) {
        guard let menuItem = sender as? NSMenuItem,
              let context = menuContextStore.resolve(tag: menuItem.tag, expectedAction: .copyPath) else {
            return
        }
        let targets = currentTargets(for: context.menuKind)
        guard !targets.isEmpty else {
            return
        }
        let text = SelectionResolver.formatPathsForClipboard(targets)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func openInVSCodeAction(_ sender: AnyObject?) {
        guard let menuItem = sender as? NSMenuItem,
              let context = menuContextStore.resolve(tag: menuItem.tag, expectedAction: .openInVSCode) else {
            return
        }
        let targets = currentTargets(for: context.menuKind)
        guard !targets.isEmpty, let token = IPCTokenStore().readToken() else {
            return
        }
        let command = KontextCommand(
            action: .openInVSCode,
            targets: targets,
            templateID: nil,
            token: token
        )
        dispatch(command)
    }

    @objc func createFileAction(_ sender: AnyObject?) {
        guard let menuItem = sender as? NSMenuItem,
              let context = menuContextStore.resolve(tag: menuItem.tag, expectedAction: .createFile),
              let templateID = context.templateID else {
            return
        }

        let controller = FIFinderSyncController.default()
        guard let directoryURL = SelectionResolver.resolveCreationDirectory(
            menuKind: context.menuKind,
            selectedItemURLs: controller.selectedItemURLs() ?? [],
            targetedURL: controller.targetedURL()
        ), let token = IPCTokenStore().readToken() else {
            return
        }
        let command = KontextCommand(
            action: .createFile,
            targets: [directoryURL],
            templateID: templateID,
            token: token
        )
        dispatch(command)
    }

    // MARK: - Helpers

    private func currentTargets(for menuKind: MenuKind) -> [URL] {
        let controller = FIFinderSyncController.default()
        return SelectionResolver.resolveTargets(
            menuKind: menuKind,
            selectedItemURLs: controller.selectedItemURLs() ?? [],
            targetedURL: controller.targetedURL()
        )
    }

    private func dispatch(_ command: KontextCommand) {
        guard let url = try? ActionURLCodec.encode(command),
              let hostAppURL = Self.enclosingHostAppURL(
                forExtensionBundleAt: Bundle(for: KontextFinderSync.self).bundleURL
              ) else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(
            [url],
            withApplicationAt: hostAppURL,
            configuration: configuration
        ) { _, _ in }
    }

    static func enclosingHostAppURL(
        forExtensionBundleAt bundleURL: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        let candidate = bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard candidate.pathExtension == "app" else {
            return nil
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return candidate
    }

    private static func mapMenuKind(_ menuKind: FIMenuKind) -> MenuKind? {
        switch menuKind {
        case .contextualMenuForItems:
            return .items
        case .contextualMenuForContainer:
            return .container
        case .contextualMenuForSidebar:
            return nil
        case .toolbarItemMenu:
            return .toolbar
        @unknown default:
            return nil
        }
    }

    private func loadCachedTemplates() -> [FileTemplate] {
        let directory = KontextConstants.templatesDirectoryURL()
        let stamp = Self.directoryStamp(for: directory)
        if let cached = stateLock.withLock({
            cachedTemplatesStamp == stamp ? cachedTemplates : nil
        }) {
            return cached
        }
        let loaded = FileTemplateCatalog.loadTemplates(templatesDirectory: directory)
        stateLock.withLock {
            cachedTemplatesStamp = stamp
            cachedTemplates = loaded
        }
        return loaded
    }

    private static func directoryStamp(for directory: URL) -> DirectoryStamp {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path) else {
            return .missing
        }
        let modificationDate = attributes[.modificationDate] as? Date
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return .present(modificationDate: modificationDate, inode: inode)
    }

    private static func vsCodeApplicationURL() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ) {
            return url
        }
        guard FileManager.default.fileExists(atPath: KontextConstants.vsCodeFallbackApplicationPath) else {
            return nil
        }
        return URL(fileURLWithPath: KontextConstants.vsCodeFallbackApplicationPath, isDirectory: true)
    }

    private func vsCodeMenuImage(for appURL: URL) -> NSImage {
        let path = appURL.path
        if let cached = stateLock.withLock({
            cachedVSCodeIconPath == path ? cachedVSCodeIcon : nil
        }) {
            return (cached.copy() as? NSImage) ?? cached
        }

        let appIcon = NSWorkspace.shared.icon(forFile: path)
        let resized = (appIcon.copy() as? NSImage) ?? appIcon
        resized.size = NSSize(width: 16, height: 16)
        stateLock.withLock {
            cachedVSCodeIconPath = path
            cachedVSCodeIcon = resized
        }
        return (resized.copy() as? NSImage) ?? resized
    }

    private func makeItem(
        title: String,
        image: NSImage?,
        action: Selector?,
        tag: Int = 0
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.image = image
        item.tag = tag
        return item
    }

    private func symbolImage(named name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func localizedTemplateTitle(_ template: FileTemplate, bundle: Bundle) -> String {
        if let key = template.localizationKey {
            return localized(key, bundle: bundle)
        }
        return template.fileName
    }

    private func localized(_ key: String, bundle: Bundle? = nil) -> String {
        let resolvedBundle = bundle ?? Bundle(for: KontextFinderSync.self)
        return KontextLocalization.localized(key, bundle: resolvedBundle)
    }
}
