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

    func testPopoverAnimationRespectsReduceMotionAndUpdatesOnAccessibilityNotification() throws {
        let motionState = MotionPreferenceStub(reduceMotion: false)
        let workspaceCenter = NotificationCenter()

        let delegate = try makeIsolatedAppDelegate(
            reduceMotionEnabled: { motionState.read() },
            workspaceNotificationCenter: workspaceCenter
        )
        delegate.configurePopover()
        XCTAssertTrue(delegate.popover.animates)

        motionState.reduceMotion = true
        workspaceCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertFalse(delegate.popover.animates)

        motionState.reduceMotion = false
        workspaceCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertTrue(delegate.popover.animates)
    }

    func testConfigurePopoverStartsNonAnimatedWhenReduceMotionIsEnabled() throws {
        let delegate = try makeIsolatedAppDelegate(reduceMotionEnabled: { true })
        delegate.configurePopover()
        XCTAssertFalse(delegate.popover.animates)
    }

    func testShowPopoverRefreshesReduceMotionPreferenceBeforeShowing() throws {
        let motionState = MotionPreferenceStub(reduceMotion: false)
        let delegate = try makeIsolatedAppDelegate(reduceMotionEnabled: { motionState.read() })
        delegate.configurePopover()
        XCTAssertTrue(delegate.popover.animates)

        motionState.reduceMotion = true
        _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        XCTAssertFalse(delegate.popover.animates)

        motionState.reduceMotion = false
        _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        XCTAssertTrue(delegate.popover.animates)
    }

    func testPopoverAccessibilityObserverIsRemovedOnTerminationAndReconfiguration() throws {
        let motionState = MotionPreferenceStub(reduceMotion: false)
        let workspaceCenter = NotificationCenter()

        let delegate = try makeIsolatedAppDelegate(
            reduceMotionEnabled: { motionState.read() },
            workspaceNotificationCenter: workspaceCenter
        )
        delegate.configurePopover()
        delegate.configurePopover()
        let countAfterConfigure = motionState.queryCount

        motionState.reduceMotion = true
        workspaceCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertEqual(
            motionState.queryCount,
            countAfterConfigure + 1,
            "Re-configuring the popover must replace rather than stack observers"
        )
        XCTAssertFalse(delegate.popover.animates)

        delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
        let countAfterTerminate = motionState.queryCount
        motionState.reduceMotion = false
        workspaceCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertEqual(motionState.queryCount, countAfterTerminate)
        XCTAssertFalse(delegate.popover.animates)
    }

    func testPopoverAccessibilityObserverIsRemovedOnDeinit() throws {
        let motionState = MotionPreferenceStub(reduceMotion: false)
        let workspaceCenter = NotificationCenter()

        do {
            let delegate = try makeIsolatedAppDelegate(
                reduceMotionEnabled: { motionState.read() },
                workspaceNotificationCenter: workspaceCenter
            )
            delegate.configurePopover()
        }

        let countAfterDeinit = motionState.queryCount
        workspaceCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        XCTAssertEqual(motionState.queryCount, countAfterDeinit)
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

@MainActor
private final class MotionPreferenceStub {
    var reduceMotion: Bool
    private(set) var queryCount = 0

    init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    func read() -> Bool {
        queryCount += 1
        return reduceMotion
    }
}
