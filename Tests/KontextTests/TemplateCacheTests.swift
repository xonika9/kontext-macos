import Foundation
import XCTest
@testable import KontextCore

final class TemplateCacheTests: XCTestCase {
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
        let state = LockedTestState(0)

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

    func testTemplateCacheRetriesAfterUnreadableEntryWithUnchangedDirectoryStamp() throws {
        let directory = try makeTempDirectory()
        try Data("# Brief".utf8).write(to: directory.appendingPathComponent("Brief.md"))

        let fileManager = UnreadableEntryFileManager()
        let results = LockedTestState<[TemplateLoadResult]>([])
        let cache = TemplateCache(
            templatesDirectoryURL: directory,
            loader: { url in
                let result = FileTemplateCatalog.loadTemplatesResult(
                    templatesDirectory: url,
                    fileManager: fileManager
                )
                results.withLock { $0.append(result) }
                return result
            }
        )
        let stamp = TemplateCache.directoryStamp(for: directory)
        let readableIDs = ["txt", "md", "custom:Brief.md"]

        XCTAssertEqual(cache.loadTemplates().map(\.id), readableIDs)
        XCTAssertEqual(results.value.map(\.isComplete), [false])

        fileManager.listsUnreadableEntry.withLock { $0 = false }
        XCTAssertEqual(TemplateCache.directoryStamp(for: directory), stamp)
        XCTAssertEqual(cache.loadTemplates().map(\.id), readableIDs)
        XCTAssertEqual(results.value.map(\.isComplete), [false, true])

        _ = cache.loadTemplates()
        XCTAssertEqual(results.value.count, 2, "A complete result must be cached")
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

        guard firstLoadEntered.wait(timeout: .now() + 5) == .success else {
            allowFirstLoadToFinish.signal()
            return XCTFail("First load never reached the loader")
        }

        currentStamp.withLock { $0 = freshStamp }
        cache.invalidate()
        let freshLoad = cache.loadTemplates()
        XCTAssertEqual(freshLoad, freshTemplates)
        XCTAssertEqual(loadCount.value, 2)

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

        guard firstLoadEntered.wait(timeout: .now() + 5) == .success else {
            allowFirstLoadToFinish.signal()
            return XCTFail("First load never reached the loader")
        }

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

    func testDirectoryStampFollowsSymlinksAndRejectsNonDirectories() throws {
        let root = try makeTempDirectory()
        let realTemplates = root.appendingPathComponent("RealTemplates", isDirectory: true)
        try FileManager.default.createDirectory(at: realTemplates, withIntermediateDirectories: true)
        let linkedTemplates = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: linkedTemplates,
            withDestinationURL: realTemplates
        )

        XCTAssertEqual(
            TemplateCache.directoryStamp(for: linkedTemplates),
            TemplateCache.directoryStamp(for: realTemplates)
        )

        let danglingLink = root.appendingPathComponent("Dangling", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: danglingLink,
            withDestinationURL: root.appendingPathComponent("Missing", isDirectory: true)
        )
        XCTAssertEqual(TemplateCache.directoryStamp(for: danglingLink), .missing)

        let regularFile = root.appendingPathComponent("NotADirectory.txt")
        try Data("x".utf8).write(to: regularFile)
        XCTAssertEqual(TemplateCache.directoryStamp(for: regularFile), .missing)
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
}

/// Lists an extra entry with no file behind it, so reading its resource values throws.
private final class UnreadableEntryFileManager: FileManager, @unchecked Sendable {
    let listsUnreadableEntry = LockedTestState(true)

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        let entries = try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        return listsUnreadableEntry.value ? [url.appendingPathComponent("Unreadable.md")] + entries : entries
    }
}
