import AppKit
import Foundation
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class AppDelegatePopoverTests: XCTestCase {
    func testNilEventTogglesPopover() {
        XCTAssertEqual(AppDelegate.statusItemClickAction(for: nil), .togglePopover)
    }

    func testLeftClickTogglesPopover() throws {
        let event = try makeMouseEvent(type: .leftMouseUp, modifiers: [])
        XCTAssertEqual(AppDelegate.statusItemClickAction(for: event), .togglePopover)
    }

    func testRightClickShowsContextMenu() throws {
        let event = try makeMouseEvent(type: .rightMouseUp, modifiers: [])
        XCTAssertEqual(AppDelegate.statusItemClickAction(for: event), .showContextMenu)
    }

    func testControlLeftClickShowsContextMenu() throws {
        let event = try makeMouseEvent(type: .leftMouseUp, modifiers: [.control])
        XCTAssertEqual(AppDelegate.statusItemClickAction(for: event), .showContextMenu)
    }

    func testMainMenuWiresSettingsAndQuitShortcuts() throws {
        let delegate = try makeIsolatedAppDelegate()
        let mainMenu = delegate.makeMainMenu()
        let appSubmenu = try XCTUnwrap(mainMenu.items.first?.submenu)
        let shortcuts = appSubmenu.items.compactMap { item -> String? in
            item.keyEquivalent.isEmpty ? nil : item.keyEquivalent
        }
        XCTAssertEqual(shortcuts, [",", "q"])
        XCTAssertTrue(appSubmenu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.target === delegate })
    }

    private func makeIsolatedAppDelegate() throws -> AppDelegate {
        let root = try makeTempDirectory(prefix: "kontext-appdelegate-popover")
        let templatesURL = root.appendingPathComponent("Templates", isDirectory: true)
        let suiteName = "dev.gotacat.Kontext.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let locator = FakeVSCodeLocator(url: nil)
        let executor = ActionExecutor(
            vsCodeLocator: locator,
            launcher: PopoverStubAppLauncher(),
            fileRevealer: PopoverStubFileRevealer(),
            templatesDirectoryURL: templatesURL
        )
        let gate = SingleInstanceGate(
            lock: InstanceLock(url: root.appendingPathComponent("instance.lock")),
            channel: PopoverStubActivationChannel(),
            sleep: { _ in }
        )

        return AppDelegate(
            tokenStore: IPCTokenStore(fileURL: root.appendingPathComponent("ipc.token")),
            configStore: KontextConfigStore(fileURL: root.appendingPathComponent("config.json")),
            extensionManager: FinderExtensionManager(
                runner: PopoverStubProcessRunner(),
                userDefaults: defaults,
                environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
            ),
            loginItem: LoginItemController(service: PopoverStubLoginItemService()),
            updates: UpdateViewModel(),
            executor: executor,
            earlyURLInterceptor: EarlyURLInterceptor(),
            singleInstanceGate: gate,
            vsCodeLocator: locator,
            notifications: PopoverStubNotificationPoster(),
            workspaceOpener: PopoverStubWorkspaceOpener(),
            templatesDirectoryURL: templatesURL
        )
    }

    private func makeMouseEvent(
        type: NSEvent.EventType,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
    }
}

private struct PopoverStubProcessRunner: ProcessRunning {
    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        ProcessResult(exitCode: 0)
    }
}

@MainActor
private final class PopoverStubLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

private struct PopoverStubNotificationPoster: NotificationPosting {
    func postConfigChanged() {}
}

private final class PopoverStubWorkspaceOpener: WorkspaceOpening {
    @discardableResult
    func open(_ url: URL) -> Bool { true }
}

private struct PopoverStubAppLauncher: ExternalAppLaunching {
    func launchVSCode(bundleIdentifier: String, applicationURL: URL, targetURLs: [URL]) async throws {}
}

private struct PopoverStubFileRevealer: FileRevealing {
    func reveal(_ urls: [URL]) {}
}

private final class PopoverStubActivationChannel: InstanceActivationChannel, @unchecked Sendable {
    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {}
    func postActivationRequest() {}
    func observeForwardedURLs(_ handler: @escaping @Sendable (URL) -> Void) {}
    func postForwardedURL(_ url: URL) {}
}
