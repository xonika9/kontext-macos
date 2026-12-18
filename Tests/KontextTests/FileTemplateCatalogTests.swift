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

    func testCollisionYieldsUntitled2ThenUntitled3() throws {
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

    func testMissingTemplatesDirectoryReturnsBuiltInsOnly() throws {
        let directory = try makeTempDirectory()
        let missing = directory.appendingPathComponent("DoesNotExist", isDirectory: true)

        let templates = FileTemplateCatalog.loadTemplates(templatesDirectory: missing)
        XCTAssertEqual(templates, FileTemplateCatalog.builtInTemplates)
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

    func testTemplateCacheRetriesAfterFailedEnumerationAndCachesSubsequentSuccess() {
        let directory = URL(fileURLWithPath: "/tmp/kontext-test-templates", isDirectory: true)
        let fixedStamp = TemplateDirectoryStamp.present(
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            inode: 42
        )
        let custom = FileTemplate(
            id: "custom:Note.md",
            fileName: "Note.md",
            localizationKey: nil,
            sourceURL: directory.appendingPathComponent("Note.md"),
            isBuiltIn: false
        )
        let expectedRecovered = FileTemplateCatalog.builtInTemplates + [custom]
        let state = LockedTestState(loadCount: 0)

        let cache = TemplateCache(
            templatesDirectoryURL: directory,
            stampProvider: { _ in fixedStamp },
            loader: { _ in
                let attempt = state.withLock { current -> Int in
                    current += 1
                    return current
                }
                if attempt == 1 {
                    return TemplateLoadResult(
                        templates: FileTemplateCatalog.builtInTemplates,
                        isComplete: false
                    )
                }
                return TemplateLoadResult(templates: expectedRecovered, isComplete: true)
            }
        )

        let first = cache.loadTemplates()
        XCTAssertEqual(first, FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(state.value, 1)

        let second = cache.loadTemplates()
        XCTAssertEqual(second, expectedRecovered)
        XCTAssertEqual(state.value, 2)

        let third = cache.loadTemplates()
        XCTAssertEqual(third, expectedRecovered)
        XCTAssertEqual(state.value, 2)
    }

    func testTemplateCacheRetriesAfterPermissionFailureWithUnchangedDirectoryStamp() throws {
        let root = try makeTempDirectory()
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let customFile = templatesDirectory.appendingPathComponent("Brief.md")
        try Data("# Brief".utf8).write(to: customFile)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: templatesDirectory.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: templatesDirectory.path)
        }

        let cache = TemplateCache(templatesDirectoryURL: templatesDirectory)
        let failedLoad = cache.loadTemplates()
        XCTAssertEqual(failedLoad, FileTemplateCatalog.builtInTemplates)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: templatesDirectory.path)
        let recoveredLoad = cache.loadTemplates()
        XCTAssertEqual(recoveredLoad.map(\.id), ["txt", "md", "custom:Brief.md"])
    }

    func testTemplateCacheDoesNotOverwriteNewerSnapshotAfterMidFlightInvalidation() {
        let directory = URL(fileURLWithPath: "/tmp/kontext-test-invalidation", isDirectory: true)
        let staleStamp = TemplateDirectoryStamp.present(
            modificationDate: Date(timeIntervalSince1970: 1_700_000_001),
            inode: 100
        )
        let freshStamp = TemplateDirectoryStamp.present(
            modificationDate: Date(timeIntervalSince1970: 1_700_000_002),
            inode: 100
        )
        let staleTemplates = FileTemplateCatalog.builtInTemplates + [
            FileTemplate(
                id: "custom:Old.md",
                fileName: "Old.md",
                localizationKey: nil,
                sourceURL: directory.appendingPathComponent("Old.md"),
                isBuiltIn: false
            )
        ]
        let freshTemplates = FileTemplateCatalog.builtInTemplates + [
            FileTemplate(
                id: "custom:New.md",
                fileName: "New.md",
                localizationKey: nil,
                sourceURL: directory.appendingPathComponent("New.md"),
                isBuiltIn: false
            )
        ]

        let currentStamp = LockedTestState(staleStamp)
        let loadCount = LockedTestState(0)
        let firstLoadEntered = DispatchSemaphore(value: 0)
        let allowFirstLoadToFinish = DispatchSemaphore(value: 0)
        let firstLoadDone = DispatchSemaphore(value: 0)

        let cache = TemplateCache(
            templatesDirectoryURL: directory,
            stampProvider: { _ in currentStamp.value },
            loader: { _ in
                let call = loadCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    firstLoadEntered.signal()
                    allowFirstLoadToFinish.wait()
                    return TemplateLoadResult(templates: staleTemplates, isComplete: true)
                }
                return TemplateLoadResult(templates: freshTemplates, isComplete: true)
            }
        )

        let staleResult = LockedTestState<[FileTemplate]>([])
        DispatchQueue.global().async {
            let loaded = cache.loadTemplates()
            staleResult.withLock { $0 = loaded }
            firstLoadDone.signal()
        }

        XCTAssertEqual(firstLoadEntered.wait(timeout: .now() + 5), .success)

        // Invalidate mid-flight and load the newer snapshot while the older load is still blocked.
        currentStamp.withLock { $0 = freshStamp }
        cache.invalidate()
        let freshLoad = cache.loadTemplates()
        XCTAssertEqual(freshLoad, freshTemplates)
        XCTAssertEqual(loadCount.value, 2)

        // Let the older load finish last; it must not overwrite the newer cached snapshot.
        allowFirstLoadToFinish.signal()
        XCTAssertEqual(firstLoadDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(staleResult.value, staleTemplates)

        let cachedAfterRace = cache.loadTemplates()
        XCTAssertEqual(cachedAfterRace, freshTemplates)
        XCTAssertEqual(loadCount.value, 2)
    }

    func testTemplateCacheDoesNotOverwriteNewerSnapshotWhenOverlappingReadFinishesFirst() {
        let directory = URL(fileURLWithPath: "/tmp/kontext-test-overlap", isDirectory: true)
        let stamp1 = TemplateDirectoryStamp.present(
            modificationDate: Date(timeIntervalSince1970: 1_700_000_010),
            inode: 200
        )
        let stamp2 = TemplateDirectoryStamp.present(
            modificationDate: Date(timeIntervalSince1970: 1_700_000_020),
            inode: 200
        )
        let staleTemplates = FileTemplateCatalog.builtInTemplates + [
            FileTemplate(
                id: "custom:Stale.md",
                fileName: "Stale.md",
                localizationKey: nil,
                sourceURL: directory.appendingPathComponent("Stale.md"),
                isBuiltIn: false
            )
        ]
        let freshTemplates = FileTemplateCatalog.builtInTemplates + [
            FileTemplate(
                id: "custom:Fresh.md",
                fileName: "Fresh.md",
                localizationKey: nil,
                sourceURL: directory.appendingPathComponent("Fresh.md"),
                isBuiltIn: false
            )
        ]

        let currentStamp = LockedTestState(stamp1)
        let loadCount = LockedTestState(0)
        let firstLoadEntered = DispatchSemaphore(value: 0)
        let allowFirstLoadToFinish = DispatchSemaphore(value: 0)
        let firstLoadDone = DispatchSemaphore(value: 0)

        let cache = TemplateCache(
            templatesDirectoryURL: directory,
            stampProvider: { _ in currentStamp.value },
            loader: { _ in
                let call = loadCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    firstLoadEntered.signal()
                    allowFirstLoadToFinish.wait()
                    return TemplateLoadResult(templates: staleTemplates, isComplete: true)
                }
                return TemplateLoadResult(templates: freshTemplates, isComplete: true)
            }
        )

        DispatchQueue.global().async {
            _ = cache.loadTemplates()
            firstLoadDone.signal()
        }

        XCTAssertEqual(firstLoadEntered.wait(timeout: .now() + 5), .success)

        // Newer read finishes and commits without an explicit invalidate().
        currentStamp.withLock { $0 = stamp2 }
        let secondLoad = cache.loadTemplates()
        XCTAssertEqual(secondLoad, freshTemplates)
        XCTAssertEqual(loadCount.value, 2)

        allowFirstLoadToFinish.signal()
        XCTAssertEqual(firstLoadDone.wait(timeout: .now() + 5), .success)

        let thirdLoad = cache.loadTemplates()
        XCTAssertEqual(thirdLoad, freshTemplates)
        XCTAssertEqual(loadCount.value, 2)
    }

    func testTemplateCacheCachesEmptyAndMissingDirectories() throws {
        let root = try makeTempDirectory()
        let missing = root.appendingPathComponent("Missing", isDirectory: true)
        let missingLoads = LockedTestState(0)
        let missingCache = TemplateCache(
            templatesDirectoryURL: missing,
            loader: { directory in
                missingLoads.withLock { $0 += 1 }
                return FileTemplateCatalog.loadTemplatesResult(templatesDirectory: directory)
            }
        )

        XCTAssertEqual(missingCache.loadTemplates(), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(missingCache.loadTemplates(), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(missingLoads.value, 1)

        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let emptyLoads = LockedTestState(0)
        let emptyCache = TemplateCache(
            templatesDirectoryURL: empty,
            loader: { directory in
                emptyLoads.withLock { $0 += 1 }
                return FileTemplateCatalog.loadTemplatesResult(templatesDirectory: directory)
            }
        )

        XCTAssertEqual(emptyCache.loadTemplates(), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(emptyCache.loadTemplates(), FileTemplateCatalog.builtInTemplates)
        XCTAssertEqual(emptyLoads.value, 1)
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

private final class LockedTestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initialValue: Value) {
        self.storage = initialValue
    }

    init(loadCount: Value) {
        self.storage = loadCount
    }

    var value: Value {
        lock.withLock { storage }
    }

    @discardableResult
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock {
            body(&storage)
        }
    }
}
