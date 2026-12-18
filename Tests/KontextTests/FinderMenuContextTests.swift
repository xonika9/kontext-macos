import Foundation
import XCTest
@testable import KontextCore

final class FinderMenuContextTests: XCTestCase {
    private let parentURL = URL(fileURLWithPath: "/Users/example/Projects", isDirectory: true)
    private let folderURL = URL(fileURLWithPath: "/Users/example/Projects/App", isDirectory: true)
    private let initialFileURL = URL(fileURLWithPath: "/Users/example/Projects/App/Old.swift", isDirectory: false)
    private let freshFileURL = URL(fileURLWithPath: "/Users/example/Projects/App/Fresh.swift", isDirectory: false)

    func testClickingMenuAAfterMenuBAndConfigInvalidationUsesMenuAContextAndFreshSelection() throws {
        let tempDir = try makeTempDirectory(prefix: "FinderMenuContextTests")

        let configStore = KontextConfigStore(fileURL: tempDir.appendingPathComponent("config.json"))
        try configStore.save(.default)
        _ = configStore.loadCached()

        let store = FinderMenuContextStore()

        // Menu A opens on items with one template order.
        let menuA = try XCTUnwrap(
            store.registerMenu(
                menuKind: .items,
                templateIDs: ["txt", "md", "custom:alpha.py", "custom:beta.sh"]
            )
        )

        // Menu B opens later from toolbar with a different template order.
        let menuB = try XCTUnwrap(
            store.registerMenu(
                menuKind: .toolbar,
                templateIDs: ["md", "custom:beta.sh", "txt"]
            )
        )

        // Simulate configDidChange invalidation while Menu A is still open.
        configStore.invalidateCacheStamp()

        // Selection changes before the user clicks an item in Menu A.
        let freshSelection = [freshFileURL]
        let freshTargeted = parentURL
        XCTAssertNotEqual(freshSelection, [initialFileURL])

        // Copy Path from Menu A resolves Menu A's .items kind with the fresh selection.
        let copyContext = try XCTUnwrap(
            store.resolve(tag: menuA.copyPathTag, expectedAction: .copyPath)
        )
        XCTAssertEqual(copyContext, FinderMenuActionContext(menuKind: .items, action: .copyPath, templateID: nil))
        let copyTargets = SelectionResolver.resolveTargets(
            menuKind: copyContext.menuKind,
            selectedItemURLs: freshSelection,
            targetedURL: freshTargeted
        )
        XCTAssertEqual(copyTargets, [freshFileURL])

        // Open in VS Code from Menu A resolves Menu A's .items kind with the fresh selection.
        let vsCodeContext = try XCTUnwrap(
            store.resolve(tag: menuA.openInVSCodeTag, expectedAction: .openInVSCode)
        )
        XCTAssertEqual(vsCodeContext, FinderMenuActionContext(menuKind: .items, action: .openInVSCode, templateID: nil))
        let vsCodeTargets = SelectionResolver.resolveTargets(
            menuKind: vsCodeContext.menuKind,
            selectedItemURLs: freshSelection,
            targetedURL: freshTargeted
        )
        XCTAssertEqual(vsCodeTargets, [freshFileURL])

        // New File from Menu A resolves Menu A's exact template ID and .items kind with the fresh selection.
        let alphaTag = try XCTUnwrap(menuA.tag(forTemplateID: "custom:alpha.py"))
        let createContext = try XCTUnwrap(
            store.resolve(tag: alphaTag, expectedAction: .createFile)
        )
        XCTAssertEqual(
            createContext,
            FinderMenuActionContext(menuKind: .items, action: .createFile, templateID: "custom:alpha.py")
        )
        let creationDirectory = SelectionResolver.resolveCreationDirectory(
            menuKind: createContext.menuKind,
            selectedItemURLs: freshSelection,
            targetedURL: freshTargeted,
            targetKind: { ($0 == self.folderURL || $0 == self.parentURL) ? .directory : .file }
        )
        XCTAssertEqual(creationDirectory, folderURL)

        // Menu B still resolves its own .toolbar menu kind and templates independently.
        let menuBCopyContext = try XCTUnwrap(
            store.resolve(tag: menuB.copyPathTag, expectedAction: .copyPath)
        )
        XCTAssertEqual(menuBCopyContext.menuKind, .toolbar)
        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: menuBCopyContext.menuKind,
                selectedItemURLs: freshSelection,
                targetedURL: freshTargeted
            ),
            [parentURL]
        )

        let menuBBetaTag = try XCTUnwrap(menuB.tag(forTemplateID: "custom:beta.sh"))
        let menuBCreateContext = try XCTUnwrap(
            store.resolve(tag: menuBBetaTag, expectedAction: .createFile)
        )
        XCTAssertEqual(menuBCreateContext.menuKind, .toolbar)
        XCTAssertEqual(menuBCreateContext.templateID, "custom:beta.sh")
    }

    func testBoundedSnapshotsEvictOldestAndRejectEvictedTags() throws {
        let store = FinderMenuContextStore(maxSnapshots: 2)

        let menu1 = try XCTUnwrap(store.registerMenu(menuKind: .items, templateIDs: ["txt", "md"]))
        let menu2 = try XCTUnwrap(store.registerMenu(menuKind: .container, templateIDs: ["md"]))
        XCTAssertEqual(store.snapshotCount, 2)
        XCTAssertEqual(store.trackedTagCount, 4 + 3)

        let menu3 = try XCTUnwrap(store.registerMenu(menuKind: .toolbar, templateIDs: ["txt"]))
        XCTAssertEqual(store.snapshotCount, 2)
        XCTAssertEqual(store.trackedTagCount, 3 + 3)

        // Every tag from Menu 1 was evicted and resolves safely to nil.
        XCTAssertNil(store.resolve(tag: menu1.copyPathTag))
        XCTAssertNil(store.resolve(tag: menu1.openInVSCodeTag))
        for item in menu1.templateItems {
            XCTAssertNil(store.resolve(tag: item.tag))
        }

        // Menu 2 and Menu 3 remain valid.
        XCTAssertEqual(store.resolve(tag: menu2.copyPathTag)?.menuKind, .container)
        XCTAssertEqual(store.resolve(tag: try XCTUnwrap(menu2.tag(forTemplateID: "md")))?.templateID, "md")
        XCTAssertEqual(store.resolve(tag: menu3.openInVSCodeTag)?.menuKind, .toolbar)
        XCTAssertEqual(store.resolve(tag: try XCTUnwrap(menu3.tag(forTemplateID: "txt")))?.templateID, "txt")
    }

    func testUnknownZeroNegativeAndMismatchedActionTagsResolveToNil() throws {
        let store = FinderMenuContextStore()
        let menu = try XCTUnwrap(store.registerMenu(menuKind: .container, templateIDs: ["txt"]))
        let txtTag = try XCTUnwrap(menu.tag(forTemplateID: "txt"))

        XCTAssertNil(store.resolve(tag: 0))
        XCTAssertNil(store.resolve(tag: -1))
        XCTAssertNil(store.resolve(tag: 999_999))
        XCTAssertNil(store.resolve(tag: 0, expectedAction: .copyPath))

        XCTAssertNil(store.resolve(tag: menu.copyPathTag, expectedAction: .openInVSCode))
        XCTAssertNil(store.resolve(tag: menu.copyPathTag, expectedAction: .createFile))
        XCTAssertNil(store.resolve(tag: menu.openInVSCodeTag, expectedAction: .copyPath))
        XCTAssertNil(store.resolve(tag: txtTag, expectedAction: .copyPath))
        XCTAssertNil(store.resolve(tag: txtTag, expectedAction: .openInVSCode))
    }

    func testSidebarMenuReturnsNilAndDoesNotEvictExistingSnapshots() throws {
        let store = FinderMenuContextStore(maxSnapshots: 1)
        let existingMenu = try XCTUnwrap(store.registerMenu(menuKind: .items, templateIDs: ["txt"]))

        XCTAssertNil(store.registerMenu(menuKind: .sidebar, templateIDs: ["txt"]))
        XCTAssertEqual(store.snapshotCount, 1)
        XCTAssertEqual(
            store.resolve(tag: existingMenu.copyPathTag, expectedAction: .copyPath),
            FinderMenuActionContext(menuKind: .items, action: .copyPath, templateID: nil)
        )
    }

    func testConcurrentRegistrationsAndResolutionsRemainConsistent() {
        let store = FinderMenuContextStore(maxSnapshots: 64)
        let iterations = 48

        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            let kind: MenuKind = index.isMultiple(of: 2) ? .items : .container
            let templateID = "custom:file-\(index).txt"
            guard let registration = store.registerMenu(menuKind: kind, templateIDs: [templateID]) else {
                XCTFail("Expected non-nil registration for non-sidebar menu")
                return
            }

            if let copyContext = store.resolve(tag: registration.copyPathTag, expectedAction: .copyPath) {
                XCTAssertEqual(copyContext.menuKind, kind)
                XCTAssertNil(copyContext.templateID)
            }
            if let templateTag = registration.tag(forTemplateID: templateID),
               let createContext = store.resolve(tag: templateTag, expectedAction: .createFile) {
                XCTAssertEqual(createContext.menuKind, kind)
                XCTAssertEqual(createContext.templateID, templateID)
            }
        }

        XCTAssertEqual(store.snapshotCount, iterations)
    }
}
