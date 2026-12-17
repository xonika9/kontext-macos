import Foundation
import XCTest
@testable import KontextCore

final class FileTemplateCatalogTests: XCTestCase {
    func testBuiltInTemplatesContainTxtAndMarkdownWithEmptyContent() {
        let templates = FileTemplateCatalog.builtInTemplates

        XCTAssertEqual(templates.count, 2)

        let txt = templates[0]
        XCTAssertEqual(txt.id, "txt")
        XCTAssertEqual(txt.fileName, "Untitled.txt")
        XCTAssertEqual(txt.localizationKey, "template.txt")
        XCTAssertEqual(txt.content, Data())
        XCTAssertTrue(txt.isBuiltIn)
        XCTAssertEqual(txt.baseName, "Untitled")
        XCTAssertEqual(txt.fileExtension, "txt")

        let md = templates[1]
        XCTAssertEqual(md.id, "md")
        XCTAssertEqual(md.fileName, "Untitled.md")
        XCTAssertEqual(md.localizationKey, "template.md")
        XCTAssertEqual(md.content, Data())
        XCTAssertTrue(md.isBuiltIn)
        XCTAssertEqual(md.baseName, "Untitled")
        XCTAssertEqual(md.fileExtension, "md")
    }

    func testAECollisionYieldsUntitled2ThenUntitled3() throws {
        let directory = try makeTempDirectory()
        let existing = directory.appendingPathComponent("Untitled.md")
        try Data("existing".utf8).write(to: existing)

        let second = FileTemplateCatalog.nextAvailableURL(
            in: directory,
            baseName: "Untitled",
            fileExtension: "md"
        )
        XCTAssertEqual(second.lastPathComponent, "Untitled 2.md")
        XCTAssertEqual(second.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))

        try Data("second".utf8).write(to: second)

        let third = FileTemplateCatalog.nextAvailableURL(
            in: directory,
            baseName: "Untitled",
            fileExtension: "md"
        )
        XCTAssertEqual(third.lastPathComponent, "Untitled 3.md")

        let original = try Data(contentsOf: existing)
        XCTAssertEqual(original, Data("existing".utf8))
        let secondContent = try Data(contentsOf: second)
        XCTAssertEqual(secondContent, Data("second".utf8))
    }

    func testNextAvailableURLUsesBaseNameWhenDirectoryIsEmpty() throws {
        let directory = try makeTempDirectory()

        let url = FileTemplateCatalog.nextAvailableURL(
            in: directory,
            baseName: "Untitled",
            fileExtension: "txt"
        )
        XCTAssertEqual(url.lastPathComponent, "Untitled.txt")

        let noExtension = directory.appendingPathComponent("Notes")
        try Data().write(to: noExtension)

        let nextNoExtension = FileTemplateCatalog.nextAvailableURL(
            in: directory,
            baseName: "Notes",
            fileExtension: ""
        )
        XCTAssertEqual(nextNoExtension.lastPathComponent, "Notes 2")
    }

    func testCustomTemplatesDiscoveredWhileIgnoringHiddenFilesDirectoriesAndSymlinks() throws {
        let root = try makeTempDirectory()
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let beta = templatesDirectory.appendingPathComponent("Beta.md")
        try Data("# Beta".utf8).write(to: beta)

        let alpha = templatesDirectory.appendingPathComponent("alpha.txt")
        try Data("alpha".utf8).write(to: alpha)

        let hidden = templatesDirectory.appendingPathComponent(".hidden.md")
        try Data("secret".utf8).write(to: hidden)

        let nestedDirectory = templatesDirectory.appendingPathComponent("Folder.md", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)

        let outside = root.appendingPathComponent("Outside.md")
        try Data("outside".utf8).write(to: outside)
        let symlink = templatesDirectory.appendingPathComponent("Linked.md")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory)

        XCTAssertEqual(templates.map(\.id), ["txt", "md", "alpha.txt", "Beta.md"])
        XCTAssertEqual(Array(templates.prefix(2)), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(templates.map(\.isBuiltIn), [true, true, false, false])

        let customAlpha = templates[2]
        XCTAssertEqual(customAlpha.fileName, "alpha.txt")
        XCTAssertNil(customAlpha.localizationKey)
        XCTAssertEqual(customAlpha.content, Data("alpha".utf8))
        XCTAssertEqual(customAlpha.baseName, "alpha")
        XCTAssertEqual(customAlpha.fileExtension, "txt")

        let customBeta = templates[3]
        XCTAssertEqual(customBeta.fileName, "Beta.md")
        XCTAssertEqual(customBeta.content, Data("# Beta".utf8))
        XCTAssertEqual(customBeta.baseName, "Beta")
        XCTAssertEqual(customBeta.fileExtension, "md")

        // Repeated loads stay deterministic.
        XCTAssertEqual(FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory), templates)
        XCTAssertEqual(FileTemplateCatalog.template(withID: "md", in: templates)?.fileName, "Untitled.md")
        XCTAssertEqual(FileTemplateCatalog.template(withID: "Beta.md", in: templates)?.content, Data("# Beta".utf8))
    }

    func testMissingTemplatesDirectoryReturnsBuiltInsOnly() throws {
        let directory = try makeTempDirectory()
        let missing = directory.appendingPathComponent("DoesNotExist", isDirectory: true)

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: missing)
        XCTAssertEqual(templates, FileTemplateCatalog.builtInTemplates)
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KontextTemplateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }
}
