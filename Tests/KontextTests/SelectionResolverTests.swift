import Foundation
import XCTest
@testable import KontextCore

final class SelectionResolverTests: XCTestCase {
    private let parentURL = URL(fileURLWithPath: "/Users/example/Documents/projects", isDirectory: true)
    private let folderURL = URL(fileURLWithPath: "/Users/example/Documents/projects/agent-skills", isDirectory: true)
    private let fileURL = URL(fileURLWithPath: "/Users/example/Documents/projects/agent-skills/README.md", isDirectory: false)

    func testAEFolderRightClickReturnsClickedFolderNotParent() {
        let targets = SelectionResolver.resolveTargets(
            menuKind: .items,
            selectedItemURLs: [folderURL],
            targetedURL: parentURL
        )

        XCTAssertEqual(targets, [folderURL])
        XCTAssertEqual(
            SelectionResolver.formatPathsForClipboard(targets),
            "/Users/example/Documents/projects/agent-skills"
        )
    }

    func testAEFileRightClickReturnsFullFilePathIncludingFilename() {
        let targets = SelectionResolver.resolveTargets(
            menuKind: .items,
            selectedItemURLs: [fileURL],
            targetedURL: folderURL
        )

        XCTAssertEqual(targets, [fileURL])
        XCTAssertEqual(
            SelectionResolver.formatPathsForClipboard(targets),
            "/Users/example/Documents/projects/agent-skills/README.md"
        )
    }

    func testAEEmptyContainerSpaceReturnsContainerFolder() {
        let targets = SelectionResolver.resolveTargets(
            menuKind: .container,
            selectedItemURLs: [],
            targetedURL: folderURL
        )

        XCTAssertEqual(targets, [folderURL])
        XCTAssertEqual(
            SelectionResolver.formatPathsForClipboard(targets),
            "/Users/example/Documents/projects/agent-skills"
        )
    }

    func testMultiSelectionReturnsAllPathsJoinedByNewlinesInOrder() {
        let targets = SelectionResolver.resolveTargets(
            menuKind: .items,
            selectedItemURLs: [fileURL, folderURL],
            targetedURL: parentURL
        )

        XCTAssertEqual(targets, [fileURL, folderURL])
        XCTAssertEqual(
            SelectionResolver.formatPathsForClipboard(targets),
            "/Users/example/Documents/projects/agent-skills/README.md\n/Users/example/Documents/projects/agent-skills"
        )
    }

    func testItemsWithoutSelectionFallsBackToTargetedURL() {
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .items, selectedItemURLs: [], targetedURL: folderURL),
            [folderURL]
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .items, selectedItemURLs: [], targetedURL: nil),
            []
        )
    }

    func testSidebarReturnsEmptyResult() {
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .sidebar, selectedItemURLs: [fileURL], targetedURL: folderURL),
            []
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .sidebar, selectedItemURLs: [], targetedURL: nil),
            []
        )
    }

    func testToolbarUsesTargetedURL() {
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .toolbar, selectedItemURLs: [], targetedURL: folderURL),
            [folderURL]
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .toolbar, selectedItemURLs: [fileURL], targetedURL: folderURL),
            [folderURL]
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(menuKind: .toolbar, selectedItemURLs: [fileURL], targetedURL: nil),
            []
        )
    }

    func testEmptyInputsReturnEmptyPathString() {
        XCTAssertEqual(SelectionResolver.resolveTargets(menuKind: .container, selectedItemURLs: [], targetedURL: nil), [])
        XCTAssertEqual(SelectionResolver.formatPathsForClipboard([]), "")
    }

    func testCreationDirectoryForClickedFileReturnsParentDirectory() {
        let directory = SelectionResolver.resolveCreationDirectory(
            menuKind: .items,
            selectedItemURLs: [fileURL],
            targetedURL: folderURL,
            isDirectory: { _ in false }
        )

        XCTAssertEqual(directory, folderURL)
    }

    func testCreationDirectoryForClickedFolderReturnsFolderItself() {
        let directory = SelectionResolver.resolveCreationDirectory(
            menuKind: .items,
            selectedItemURLs: [folderURL],
            targetedURL: parentURL,
            isDirectory: { $0 == folderURL }
        )

        XCTAssertEqual(directory, folderURL)
    }

    func testCreationDirectoryForContainerAndToolbarReturnsTargetedURL() {
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .container,
                selectedItemURLs: [],
                targetedURL: folderURL,
                isDirectory: { _ in false }
            ),
            folderURL
        )
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .toolbar,
                selectedItemURLs: [fileURL],
                targetedURL: folderURL,
                isDirectory: { _ in false }
            ),
            folderURL
        )
    }

    func testCreationDirectoryForItemsWithoutSelectionUsesTargetedURL() {
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [],
                targetedURL: folderURL,
                isDirectory: { _ in false }
            ),
            folderURL
        )
    }

    func testCreationDirectoryForSidebarIsNil() {
        XCTAssertNil(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .sidebar,
                selectedItemURLs: [fileURL],
                targetedURL: folderURL,
                isDirectory: { _ in true }
            )
        )
    }
}
