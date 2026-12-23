import AppKit
import Foundation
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

    func testPopoverFollowsAppAppearanceChanges() throws {
        let app = NSApplication.shared
        let previousAppearance = app.appearance
        defer { app.appearance = previousAppearance }
        app.appearance = NSAppearance(named: .aqua)

        let delegate = try makeIsolatedAppDelegate()
        delegate.configurePopover()
        XCTAssertEqual(delegate.popover.appearance?.name, .aqua)
        XCTAssertEqual(delegate.popover.contentSize, NSSize(width: 420, height: 500))

        app.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(delegate.popover.appearance?.name, .darkAqua)

        delegate.installPopoverContentIfNeeded()
        let root = try XCTUnwrap(delegate.popover.contentViewController).view
        XCTAssertNil(root.appearance)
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
