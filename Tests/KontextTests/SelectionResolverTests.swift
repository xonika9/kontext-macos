import Darwin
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
            targetKind: { _ in .file }
        )

        XCTAssertEqual(directory, folderURL)
    }

    func testCreationDirectoryForClickedFolderReturnsFolderItself() {
        let directory = SelectionResolver.resolveCreationDirectory(
            menuKind: .items,
            selectedItemURLs: [folderURL],
            targetedURL: parentURL,
            targetKind: { $0 == folderURL ? .directory : .file }
        )

        XCTAssertEqual(directory, folderURL)
    }

    func testCreationDirectoryForUnknownTargetReturnsNilWithoutFallingBackToParentOrSecondItem() {
        let directory = SelectionResolver.resolveCreationDirectory(
            menuKind: .items,
            selectedItemURLs: [folderURL, fileURL],
            targetedURL: parentURL,
            targetKind: { url in
                url == folderURL ? .unknown : .file
            }
        )

        XCTAssertNil(directory)
    }

    func testCreationDirectoryForContainerAndToolbarReturnsTargetedURL() {
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .container,
                selectedItemURLs: [],
                targetedURL: folderURL,
                targetKind: { _ in .unknown }
            ),
            folderURL
        )
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .toolbar,
                selectedItemURLs: [fileURL],
                targetedURL: folderURL,
                targetKind: { _ in .unknown }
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
                targetKind: { _ in .unknown }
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
                targetKind: { _ in .directory }
            )
        )
    }

    func testDefaultTargetKindAndCreationDirectoryForRealAndVanishedItems() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kontext-selection-resolver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let existingFolder = tempRoot.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: existingFolder, withIntermediateDirectories: true)

        let existingFile = existingFolder.appendingPathComponent("note.txt", isDirectory: false)
        try Data("hello".utf8).write(to: existingFile)

        let vanishedFolder = tempRoot.appendingPathComponent("vanished", isDirectory: true)
        try FileManager.default.createDirectory(at: vanishedFolder, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: vanishedFolder)

        XCTAssertEqual(SelectionResolver.defaultTargetKind(existingFolder), .directory)
        XCTAssertEqual(SelectionResolver.defaultTargetKind(existingFile), .file)
        XCTAssertEqual(SelectionResolver.defaultTargetKind(vanishedFolder), .unknown)

        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [existingFolder],
                targetedURL: tempRoot
            ),
            existingFolder
        )
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [existingFile],
                targetedURL: existingFolder
            ),
            existingFolder
        )
        XCTAssertNil(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [vanishedFolder],
                targetedURL: tempRoot
            )
        )
    }

    func testDefaultTargetKindUsesFinderHintsOnPermissionRefusal() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses directory search permission checks")

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kontext-selection-eacces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempRoot.path)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let inaccessibleFile = tempRoot.appendingPathComponent("secret.txt", isDirectory: false)
        try Data("secret".utf8).write(to: inaccessibleFile)
        let inaccessibleFolder = tempRoot.appendingPathComponent("subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: inaccessibleFolder, withIntermediateDirectories: true)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tempRoot.path)

        XCTAssertEqual(SelectionResolver.defaultTargetKind(inaccessibleFile), .file)
        XCTAssertEqual(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [inaccessibleFile],
                targetedURL: tempRoot
            ),
            tempRoot
        )
        XCTAssertEqual(SelectionResolver.defaultTargetKind(inaccessibleFolder), .directory)
    }

    func testMixedSelectionWithNonFileURLIsRejectedAsWhole() throws {
        let remoteURL = try XCTUnwrap(URL(string: "https://example.com/file.txt"))

        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: .items,
                selectedItemURLs: [fileURL, remoteURL],
                targetedURL: folderURL
            ),
            []
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: .items,
                selectedItemURLs: [remoteURL, fileURL],
                targetedURL: folderURL
            ),
            []
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: .items,
                selectedItemURLs: [],
                targetedURL: remoteURL
            ),
            []
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: .container,
                selectedItemURLs: [],
                targetedURL: remoteURL
            ),
            []
        )
        XCTAssertEqual(
            SelectionResolver.resolveTargets(
                menuKind: .toolbar,
                selectedItemURLs: [],
                targetedURL: remoteURL
            ),
            []
        )

        XCTAssertEqual(SelectionResolver.defaultTargetKind(remoteURL), .unknown)
        XCTAssertNil(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .items,
                selectedItemURLs: [fileURL, remoteURL],
                targetedURL: folderURL,
                targetKind: { _ in .file }
            )
        )
        XCTAssertNil(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .container,
                selectedItemURLs: [],
                targetedURL: remoteURL
            )
        )
        XCTAssertNil(
            SelectionResolver.resolveCreationDirectory(
                menuKind: .toolbar,
                selectedItemURLs: [],
                targetedURL: remoteURL
            )
        )
    }
}
