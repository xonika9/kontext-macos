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
