import AppKit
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
