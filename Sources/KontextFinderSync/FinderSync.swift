import AppKit
import FinderSync
import Foundation
import KontextCore

@MainActor
@objc(KontextFinderSync)
final class KontextFinderSync: FIFinderSync, @unchecked Sendable {
    private static let vsCodeFallbackPath = "/Applications/Visual Studio Code.app"
    private static let copyPathSymbolName = "doc.on.doc"
    private static let openInVSCodeSymbolName = "chevron.left.forwardslash.chevron.right"
    private static let createFileSymbolName = "doc.badge.plus"
    private static let templateSymbolName = "doc.text"
    private static let toolbarSymbolName = "ellipsis.rectangle"
    private static let toolbarFallbackSymbolName = "doc.on.clipboard"

    private var configStore = KontextConfigStore()
    private var lastMenuKind: MenuKind = .items
    private var lastTemplatesSnapshot: [FileTemplate] = []
    private nonisolated(unsafe) var configObserver: NSObjectProtocol?

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/", isDirectory: true)]

        configObserver = DistributedNotificationCenter.default().addObserver(
            forName: KontextConstants.configChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateCachedState()
            }
        }
    }

    deinit {
        if let configObserver {
            DistributedNotificationCenter.default().removeObserver(configObserver)
        }
    }

    private func invalidateCachedState() {
        configStore.invalidateCacheStamp()
        lastTemplatesSnapshot = []
    }

    // MARK: - Toolbar item

    override nonisolated var toolbarItemName: String {
        MainActor.assumeIsolated { localized("toolbar.name") }
    }

    override nonisolated var toolbarItemToolTip: String {
        MainActor.assumeIsolated { localized("toolbar.tooltip") }
    }

    override nonisolated var toolbarItemImage: NSImage {
        nonisolated(unsafe) var result = NSImage()
        MainActor.assumeIsolated {
            result = toolbarImage()
        }
        return result
    }

    private func toolbarImage() -> NSImage {
        let image = NSImage(systemSymbolName: Self.toolbarSymbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: Self.toolbarFallbackSymbolName, accessibilityDescription: nil)
            ?? NSImage()
        image.isTemplate = true
        return image
    }

    // MARK: - Menu

    override nonisolated func menu(for menuKind: FIMenuKind) -> NSMenu? {
        nonisolated(unsafe) var result: NSMenu?
        MainActor.assumeIsolated {
            result = buildMenu(for: menuKind)
        }
        return result
    }

    private func buildMenu(for menuKind: FIMenuKind) -> NSMenu? {
        guard let mappedKind = Self.mapMenuKind(menuKind) else {
            return nil
        }
        lastMenuKind = mappedKind

        let config = configStore.loadCached()
        let bundle = Bundle(for: KontextFinderSync.self)
        let menu = NSMenu(title: "Kontext")

        let createFileEnabled = config.actions.contains { entry in
            entry.id == .createFile && entry.isEnabled
        }
        let templates: [FileTemplate]
        if createFileEnabled {
            templates = FileTemplateCatalog.loadTemplates(
                templatesDirectory: KontextConstants.templatesDirectoryURL()
            )
        } else {
            templates = []
        }
        lastTemplatesSnapshot = templates

        for entry in config.actions where entry.isEnabled {
            guard let descriptor = KontextAction.descriptor(for: entry.id),
                  descriptor.supportedContexts.contains(mappedKind) else {
                continue
            }

            switch entry.id {
            case .copyPath:
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let item = makeItem(
                    title: title,
                    image: symbolImage(named: Self.copyPathSymbolName),
                    action: #selector(copyPathAction(_:))
                )
                menu.addItem(item)

            case .openInVSCode:
                guard Self.isVSCodeInstalled() else {
                    continue
                }
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let item = makeItem(
                    title: title,
                    image: vsCodeMenuImage(),
                    action: #selector(openInVSCodeAction(_:))
                )
                menu.addItem(item)

            case .createFile:
                guard !templates.isEmpty else {
                    continue
                }
                let title = localized(descriptor.localizationKey, bundle: bundle)
                let parentItem = makeItem(
                    title: title,
                    image: symbolImage(named: Self.createFileSymbolName),
                    action: nil
                )
                let submenu = NSMenu(title: title)
                for (index, template) in templates.enumerated() {
                    let templateTitle = localizedTemplateTitle(template, bundle: bundle)
                    let subItem = makeItem(
                        title: templateTitle,
                        image: symbolImage(named: Self.templateSymbolName),
                        action: #selector(createFileAction(_:)),
                        tag: index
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

    @objc func copyPathAction(_: AnyObject?) {
        let targets = currentTargets()
        guard !targets.isEmpty else {
            return
        }
        let text = SelectionResolver.formatPathsForClipboard(targets)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func openInVSCodeAction(_: AnyObject?) {
        let targets = currentTargets()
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
              lastTemplatesSnapshot.indices.contains(menuItem.tag) else {
            return
        }
        let template = lastTemplatesSnapshot[menuItem.tag]
        let controller = FIFinderSyncController.default()
        guard let directoryURL = SelectionResolver.resolveCreationDirectory(
            menuKind: lastMenuKind,
            selectedItemURLs: controller.selectedItemURLs() ?? [],
            targetedURL: controller.targetedURL()
        ), let token = IPCTokenStore().readToken() else {
            return
        }
        let command = KontextCommand(
            action: .createFile,
            targets: [directoryURL],
            templateID: template.id,
            token: token
        )
        dispatch(command)
    }

    // MARK: - Helpers

    private func currentTargets() -> [URL] {
        let controller = FIFinderSyncController.default()
        return SelectionResolver.resolveTargets(
            menuKind: lastMenuKind,
            selectedItemURLs: controller.selectedItemURLs() ?? [],
            targetedURL: controller.targetedURL()
        )
    }

    private func dispatch(_ command: KontextCommand) {
        guard let url = try? ActionURLCodec.encode(command) else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let hostAppURL = Self.enclosingHostAppURL(
            forExtensionBundleAt: Bundle(for: KontextFinderSync.self).bundleURL
        ) {
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: hostAppURL,
                configuration: configuration
            ) { _, _ in }
        } else {
            NSWorkspace.shared.open(url, configuration: configuration) { _, _ in }
        }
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

    private static func isVSCodeInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: KontextConstants.vsCodeBundleIdentifier) != nil
            || FileManager.default.fileExists(atPath: vsCodeFallbackPath)
    }

    private func vsCodeMenuImage() -> NSImage {
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ) ?? (FileManager.default.fileExists(atPath: Self.vsCodeFallbackPath)
            ? URL(fileURLWithPath: Self.vsCodeFallbackPath, isDirectory: true)
            : nil) else {
            return symbolImage(named: Self.openInVSCodeSymbolName) ?? NSImage()
        }

        let appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        let targetSize = NSSize(width: 16, height: 16)
        let resized = NSImage(size: targetSize, flipped: false) { rect in
            appIcon.draw(in: rect)
            return true
        }
        return resized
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
