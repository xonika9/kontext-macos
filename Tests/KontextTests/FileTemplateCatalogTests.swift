import Darwin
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
        XCTAssertNil(txt.sourceURL)
        XCTAssertTrue(txt.isBuiltIn)
        XCTAssertEqual(txt.baseName, "Untitled")
        XCTAssertEqual(txt.fileExtension, "txt")

        let md = templates[1]
        XCTAssertEqual(md.id, "md")
        XCTAssertEqual(md.fileName, "Untitled.md")
        XCTAssertEqual(md.localizationKey, "template.md")
        XCTAssertNil(md.sourceURL)
        XCTAssertTrue(md.isBuiltIn)
        XCTAssertEqual(md.baseName, "Untitled")
        XCTAssertEqual(md.fileExtension, "md")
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

        XCTAssertEqual(
            templates.map(\.id),
            ["txt", "md", "custom:alpha.txt", "custom:Beta.md"]
        )
        XCTAssertEqual(Array(templates.prefix(2)), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(templates.map(\.isBuiltIn), [true, true, false, false])

        let customAlpha = templates[2]
        XCTAssertEqual(customAlpha.fileName, "alpha.txt")
        XCTAssertNil(customAlpha.localizationKey)
        XCTAssertEqual(customAlpha.sourceURL?.resolvingSymlinksInPath(), alpha.resolvingSymlinksInPath())
        XCTAssertEqual(customAlpha.baseName, "alpha")
        XCTAssertEqual(customAlpha.fileExtension, "txt")

        let customBeta = templates[3]
        XCTAssertEqual(customBeta.fileName, "Beta.md")
        XCTAssertEqual(customBeta.sourceURL?.resolvingSymlinksInPath(), beta.resolvingSymlinksInPath())
        XCTAssertEqual(customBeta.baseName, "Beta")
        XCTAssertEqual(customBeta.fileExtension, "md")

        XCTAssertEqual(FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory), templates)
        XCTAssertEqual(FileTemplateCatalog.template(withID: "md", in: templates)?.fileName, "Untitled.md")
        XCTAssertEqual(
            FileTemplateCatalog.template(withID: "custom:Beta.md", in: templates)?
                .sourceURL?.resolvingSymlinksInPath(),
            beta.resolvingSymlinksInPath()
        )
        XCTAssertEqual(
            try Data(contentsOf: XCTUnwrap(
                FileTemplateCatalog.template(withID: "custom:Beta.md", in: templates)?.sourceURL
            )),
            Data("# Beta".utf8)
        )
    }

    func testCustomTemplatesNamedLikeBuiltInsAreNamespacedWithoutCollision() throws {
        let root = try makeTempDirectory()
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let customMD = templatesDirectory.appendingPathComponent("md")
        let customTXT = templatesDirectory.appendingPathComponent("txt")
        try Data("custom markdown".utf8).write(to: customMD)
        try Data("custom text".utf8).write(to: customTXT)

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory)

        XCTAssertEqual(
            templates.map(\.id),
            ["txt", "md", "custom:md", "custom:txt"]
        )
        let builtInMD = try XCTUnwrap(FileTemplateCatalog.template(withID: "md", in: templates))
        XCTAssertTrue(builtInMD.isBuiltIn)
        XCTAssertEqual(builtInMD.fileName, "Untitled.md")
        XCTAssertNil(builtInMD.sourceURL)

        let builtInTXT = try XCTUnwrap(FileTemplateCatalog.template(withID: "txt", in: templates))
        XCTAssertTrue(builtInTXT.isBuiltIn)
        XCTAssertEqual(builtInTXT.fileName, "Untitled.txt")
        XCTAssertNil(builtInTXT.sourceURL)

        let customMDTemplate = try XCTUnwrap(
            FileTemplateCatalog.template(withID: "custom:md", in: templates)
        )
        XCTAssertFalse(customMDTemplate.isBuiltIn)
        XCTAssertEqual(customMDTemplate.fileName, "md")
        XCTAssertEqual(customMDTemplate.sourceURL?.resolvingSymlinksInPath(), customMD.resolvingSymlinksInPath())
        XCTAssertEqual(customMDTemplate.baseName, "md")
        XCTAssertEqual(customMDTemplate.fileExtension, "")

        let customTXTTemplate = try XCTUnwrap(
            FileTemplateCatalog.template(withID: "custom:txt", in: templates)
        )
        XCTAssertFalse(customTXTTemplate.isBuiltIn)
        XCTAssertEqual(customTXTTemplate.fileName, "txt")
        XCTAssertEqual(customTXTTemplate.sourceURL?.resolvingSymlinksInPath(), customTXT.resolvingSymlinksInPath())
    }

    func testLoadingCustomTemplatesDoesNotReadFileContents() throws {
        let root = try makeTempDirectory()
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let unreadable = templatesDirectory.appendingPathComponent("Restricted.md")
        try Data("secret".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path)
        }

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory)

        let template = try XCTUnwrap(
            FileTemplateCatalog.template(withID: "custom:Restricted.md", in: templates)
        )
        XCTAssertEqual(template.sourceURL?.resolvingSymlinksInPath(), unreadable.resolvingSymlinksInPath())
        XCTAssertFalse(template.isBuiltIn)
    }

    func testLoadTemplatesResultDistinguishesMissingDirectoryFromEnumerationFailure() throws {
        let root = try makeTempDirectory()
        let missing = root.appendingPathComponent("DoesNotExist", isDirectory: true)
        let missingResult = FileTemplateCatalog.loadTemplatesResult(templatesDirectory: missing)
        XCTAssertEqual(missingResult.templates, FileTemplateCatalog.builtInTemplates)
        XCTAssertTrue(missingResult.isComplete)

        let emptyDir = root.appendingPathComponent("EmptyTemplates", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyResult = FileTemplateCatalog.loadTemplatesResult(templatesDirectory: emptyDir)
        XCTAssertEqual(emptyResult.templates, FileTemplateCatalog.builtInTemplates)
        XCTAssertTrue(emptyResult.isComplete)

        let restrictedDir = root.appendingPathComponent("RestrictedTemplates", isDirectory: true)
        try FileManager.default.createDirectory(at: restrictedDir, withIntermediateDirectories: true)
        let customFile = restrictedDir.appendingPathComponent("Spec.md")
        try Data("# Spec".utf8).write(to: customFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restrictedDir.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restrictedDir.path)
        }

        let failedResult = FileTemplateCatalog.loadTemplatesResult(templatesDirectory: restrictedDir)
        XCTAssertEqual(failedResult.templates, FileTemplateCatalog.builtInTemplates)
        XCTAssertFalse(failedResult.isComplete)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restrictedDir.path)
        let recoveredResult = FileTemplateCatalog.loadTemplatesResult(templatesDirectory: restrictedDir)
        XCTAssertTrue(recoveredResult.isComplete)
        XCTAssertEqual(recoveredResult.templates.map(\.id), ["txt", "md", "custom:Spec.md"])
    }

    func testLoadTemplatesIgnoresFIFOWithoutHanging() throws {
        let root = try makeTempDirectory()
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let regular = templatesDirectory.appendingPathComponent("Note.md")
        try Data("# Note".utf8).write(to: regular)
        let fifo = templatesDirectory.appendingPathComponent("Pipe.md")
        XCTAssertEqual(fifo.path.withCString { Darwin.mkfifo($0, 0o600) }, 0)

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: templatesDirectory)
        XCTAssertEqual(templates.map(\.id), ["txt", "md", "custom:Note.md"])
    }

    func testNextAvailableIndexSkipsPast100AndPicksGaps() {
        let occupied150 = Set((1...150).map {
            FileTemplateCatalog.candidateName(baseName: "Untitled", fileExtension: "txt", index: $0)
        })
        XCTAssertEqual(
            FileTemplateCatalog.nextAvailableIndex(
                baseName: "Untitled",
                fileExtension: "txt",
                existingNames: occupied150
            ),
            151
        )

        var withGap = occupied150
        withGap.remove("Untitled 107.txt")
        XCTAssertEqual(
            FileTemplateCatalog.nextAvailableIndex(
                baseName: "Untitled",
                fileExtension: "txt",
                existingNames: withGap
            ),
            107
        )

        let lowercasedOccupied = Set(occupied150.map { $0.lowercased() })
        XCTAssertEqual(
            FileTemplateCatalog.nextAvailableIndex(
                baseName: "Untitled",
                fileExtension: "txt",
                existingNames: lowercasedOccupied,
                caseSensitive: false
            ),
            151
        )
    }
}
