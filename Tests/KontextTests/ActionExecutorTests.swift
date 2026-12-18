import Darwin
import Foundation
import KontextCore
import XCTest
@testable import Kontext

final class ActionExecutorTests: XCTestCase {
    // MARK: - openInVSCode

    func testOpenInVSCodeLaunchesFrontmostWithBundleIdentifierAndAllExistingTargets() async throws {
        let root = try makeTempDirectory()
        let folder = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("README.md")
        try Data("# Kontext".utf8).write(to: file)

        let applicationURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
        let locator = FakeVSCodeLocator(url: applicationURL)
        let launcher = FakeAppLauncher()
        let executor = makeExecutor(locator: locator, launcher: launcher, root: root)

        try await executor.openInVSCode(targets: [folder, file])

        let calls = launcher.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.bundleIdentifier, "com.microsoft.VSCode")
        XCTAssertEqual(calls.first?.applicationURL, applicationURL)
        XCTAssertEqual(calls.first?.targetURLs, [folder.standardizedFileURL, file.standardizedFileURL])
    }

    func testOpenInVSCodeStandardizesTargetPathsBeforeValidationAndLaunch() async throws {
        let root = try makeTempDirectory()
        let file = root.appendingPathComponent("note.txt")
        try Data().write(to: file)
        let nonStandardTarget = root
            .appendingPathComponent(".", isDirectory: true)
            .appendingPathComponent("note.txt")

        let launcher = FakeAppLauncher()
        let executor = makeExecutor(launcher: launcher, root: root)

        try await executor.openInVSCode(targets: [nonStandardTarget])

        XCTAssertEqual(launcher.calls.first?.targetURLs, [file.standardizedFileURL])
    }

    func testOpenInVSCodeThrowsWhenVSCodeIsNotInstalled() async throws {
        let root = try makeTempDirectory()
        let target = root.appendingPathComponent("file.txt")
        try Data().write(to: target)

        let launcher = FakeAppLauncher()
        let executor = makeExecutor(locator: FakeVSCodeLocator(url: nil), launcher: launcher, root: root)

        do {
            try await executor.openInVSCode(targets: [target])
            XCTFail("Expected vsCodeNotInstalled")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .vsCodeNotInstalled)
        }
        XCTAssertTrue(launcher.calls.isEmpty)
    }

    func testOpenInVSCodeThrowsWhenAnyTargetIsMissing() async throws {
        let root = try makeTempDirectory()
        let existing = root.appendingPathComponent("existing.txt")
        try Data().write(to: existing)
        let missing = root.appendingPathComponent("missing.txt")

        let launcher = FakeAppLauncher()
        let executor = makeExecutor(launcher: launcher, root: root)

        do {
            try await executor.openInVSCode(targets: [existing, missing])
            XCTFail("Expected targetNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .targetNotFound)
        }
        XCTAssertTrue(launcher.calls.isEmpty)
    }

    func testOpenInVSCodeRejectsEmptyTargets() async throws {
        let root = try makeTempDirectory()
        let launcher = FakeAppLauncher()
        let executor = makeExecutor(launcher: launcher, root: root)

        do {
            try await executor.openInVSCode(targets: [])
            XCTFail("Expected noTargets")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .noTargets)
        }
        XCTAssertTrue(launcher.calls.isEmpty)
    }

    // MARK: - createFile

    func testCreateFileCreatesUntitledMarkdownThenSecondFileOnCollision() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("Untitled.md")
        try Data("existing".utf8).write(to: existing)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        let second = try executor.createFile(destination: destination, templateID: "md")
        XCTAssertEqual(second.lastPathComponent, "Untitled 2.md")
        XCTAssertEqual(try Data(contentsOf: second), Data())
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing".utf8))
        XCTAssertEqual(revealer.revealedBatches, [[second]])

        let third = try executor.createFile(destination: destination, templateID: "md")
        XCTAssertEqual(third.lastPathComponent, "Untitled 3.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: third.path))
        XCTAssertEqual(revealer.revealedBatches, [[second], [third]])

        let originalCreator = makeExecutor(revealer: FakeFileRevealer(), root: root)
        let freshDirectory = root.appendingPathComponent("Fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: freshDirectory, withIntermediateDirectories: true)
        let first = try originalCreator.createFile(destination: freshDirectory, templateID: "md")
        XCTAssertEqual(first.lastPathComponent, "Untitled.md")
        XCTAssertEqual(try Data(contentsOf: first), Data())
    }

    func testCreateFileCreatesBuiltInTextTemplateAndAcceptsDotPrefixedID() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        let created = try executor.createFile(destination: destination, templateID: ".txt")
        XCTAssertEqual(created.lastPathComponent, "Untitled.txt")
        XCTAssertEqual(try Data(contentsOf: created), Data())
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFileCopiesCustomTemplateContentAndAvoidsCollision() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let templateURL = templatesDirectory.appendingPathComponent("Meeting.md")
        let templateContent = Data("# Agenda\n- Item 1\n".utf8)
        try templateContent.write(to: templateURL)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root, templatesDirectory: templatesDirectory)

        let first = try executor.createFile(destination: destination, templateID: "Meeting.md")
        XCTAssertEqual(first.lastPathComponent, "Meeting.md")
        XCTAssertEqual(try Data(contentsOf: first), templateContent)

        let second = try executor.createFile(destination: destination, templateID: "Meeting.md")
        XCTAssertEqual(second.lastPathComponent, "Meeting 2.md")
        XCTAssertEqual(try Data(contentsOf: second), templateContent)
        XCTAssertEqual(revealer.revealedBatches, [[first], [second]])
    }

    func testCreateFileUsesExclusiveCreationWhenCopyCollidesAndPreservesExistingFile() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let templateURL = templatesDirectory.appendingPathComponent("Meeting.md")
        let templateContent = Data("# Agenda\n".utf8)
        try templateContent.write(to: templateURL)

        let collider = ForcedCollisionInjector(maxCollisions: 1)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            beforeCreateCandidate: { candidate in
                collider.maybeCollide(at: candidate)
            }
        )

        let created = try executor.createFile(
            destination: destination,
            templateID: "custom:Meeting.md"
        )

        XCTAssertEqual(collider.collisionCount, 1)
        XCTAssertEqual(
            collider.simulatedCollisionURLs.first?.lastPathComponent,
            "Meeting.md"
        )
        XCTAssertEqual(created.lastPathComponent, "Meeting 2.md")
        XCTAssertEqual(try Data(contentsOf: created), templateContent)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Meeting.md")),
            Data("concurrent creator".utf8)
        )
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFileCopiesMultiChunkBinaryTemplateByteForByte() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let templateURL = templatesDirectory.appendingPathComponent("Payload.bin")
        let bytes = (0..<(150 * 1024)).map { UInt8(($0 &* 31 &+ 17) & 0xFF) }
        let templateContent = Data(bytes)
        try templateContent.write(to: templateURL)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root, templatesDirectory: templatesDirectory)

        let created = try executor.createFile(destination: destination, templateID: "custom:Payload.bin")
        XCTAssertEqual(created.lastPathComponent, "Payload.bin")
        XCTAssertEqual(try Data(contentsOf: created), templateContent)
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFileCleansUpPartialFileOnWriteFailureWithoutTouchingExistingFiles() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let preExisting = destination.appendingPathComponent("Report.bin")
        try Data("pre-existing".utf8).write(to: preExisting)

        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let templateURL = templatesDirectory.appendingPathComponent("Report.bin")
        let templateContent = Data(repeating: 0xAB, count: 128 * 1024)
        try templateContent.write(to: templateURL)

        let writeTracker = FailingWriteInjector(failOnCall: 2, errorCode: ENOSPC)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            writeChunk: { fd, buffer, count in
                writeTracker.write(fd: fd, buffer: buffer, count: count)
            }
        )

        let expectedPartial = destination.appendingPathComponent("Report 2.bin")
        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Report.bin")
            XCTFail("Expected creationFailed on write error")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }

        XCTAssertEqual(writeTracker.callCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPartial.path))
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Report.bin"])
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRejectsTemplateSwappedForSymlinkWithoutCreatingOrRevealing() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let templateURL = templatesDirectory.appendingPathComponent("Swap.md")
        try Data("original".utf8).write(to: templateURL)
        let outsideSecret = root.appendingPathComponent("Secret.txt")
        try Data("do not copy".utf8).write(to: outsideSecret)

        let catalog = SwappingTemplateCatalog {
            try? FileManager.default.removeItem(at: templateURL)
            try? FileManager.default.createSymbolicLink(at: templateURL, withDestinationURL: outsideSecret)
        }
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            templateCatalog: catalog
        )

        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Swap.md")
            XCTFail("Expected creationFailed for symlink template")
        } catch {
            guard case .creationFailed = error as? ActionExecutorError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRejectsTemplateSwappedForDirectoryWithoutCreatingOrRevealing() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let templateURL = templatesDirectory.appendingPathComponent("Swap.md")
        try Data("original".utf8).write(to: templateURL)

        let catalog = SwappingTemplateCatalog {
            try? FileManager.default.removeItem(at: templateURL)
            try? FileManager.default.createDirectory(at: templateURL, withIntermediateDirectories: true)
        }
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            templateCatalog: catalog
        )

        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Swap.md")
            XCTFail("Expected creationFailed for directory template")
        } catch {
            guard case .creationFailed = error as? ActionExecutorError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRejectsTemplateSwappedForFIFOWithoutHangingCreatingOrRevealing() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let templateURL = templatesDirectory.appendingPathComponent("Swap.md")
        try Data("original".utf8).write(to: templateURL)

        let catalog = SwappingTemplateCatalog {
            try? FileManager.default.removeItem(at: templateURL)
            _ = templateURL.path.withCString { Darwin.mkfifo($0, 0o600) }
        }
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            templateCatalog: catalog
        )

        let start = Date()
        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Swap.md")
            XCTFail("Expected creationFailed for FIFO template")
        } catch {
            guard case .creationFailed = error as? ActionExecutorError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "Opening a FIFO template must not hang")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileContinuesNumberingBeyond100AndFillsGaps() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        for index in 1...150 {
            let url = FileTemplateCatalog.candidateURL(
                in: destination,
                baseName: "Untitled",
                fileExtension: "txt",
                index: index
            )
            try Data("occupied \(index)".utf8).write(to: url)
        }

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        let created151 = try executor.createFile(destination: destination, templateID: "txt")
        XCTAssertEqual(created151.lastPathComponent, "Untitled 151.txt")
        XCTAssertEqual(try Data(contentsOf: created151), Data())

        let gapURL = FileTemplateCatalog.candidateURL(
            in: destination,
            baseName: "Untitled",
            fileExtension: "txt",
            index: 107
        )
        try FileManager.default.removeItem(at: gapURL)

        let created107 = try executor.createFile(destination: destination, templateID: "txt")
        XCTAssertEqual(created107.lastPathComponent, "Untitled 107.txt")
        XCTAssertEqual(try Data(contentsOf: created107), Data())
        XCTAssertEqual(revealer.revealedBatches, [[created151], [created107]])
    }

    func testCreateFileBoundsRetriesOnPerpetualConcurrentCollisionsAndPreservesForeignFiles() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let collider = ForcedCollisionInjector(maxCollisions: .max)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            beforeCreateCandidate: { candidate in
                collider.maybeCollide(at: candidate)
            }
        )

        do {
            _ = try executor.createFile(destination: destination, templateID: "txt")
            XCTFail("Expected creationFailed after bounded collision retries")
        } catch {
            guard case .creationFailed = error as? ActionExecutorError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertEqual(collider.collisionCount, 101)
        for url in collider.simulatedCollisionURLs {
            XCTAssertEqual(try Data(contentsOf: url), Data("concurrent creator".utf8))
        }
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileNeverOverwritesExistingOrConcurrentlyCreatedFiles() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("Untitled.txt")
        try Data("existing".utf8).write(to: existing)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)
        let results = ConcurrentCreationResults()

        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                let created = try executor.createFile(destination: destination, templateID: "txt")
                results.recordSuccess(created)
            } catch {
                results.recordFailure(error)
            }
        }

        XCTAssertTrue(results.failures.isEmpty)
        let createdURLs = results.createdURLs
        XCTAssertEqual(createdURLs.count, 8)
        XCTAssertEqual(
            Set(createdURLs.map(\.lastPathComponent)),
            Set((2...9).map { "Untitled \($0).txt" }),
            "Concurrent creations must advance to distinct candidates without overwriting"
        )
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing".utf8))
        let namesOnDisk = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertEqual(namesOnDisk.count, 9)
        for url in createdURLs {
            XCTAssertEqual(try Data(contentsOf: url), Data())
        }
        XCTAssertEqual(revealer.revealedBatches.count, 8)
    }

    func testCreateFileKeepsBuiltInIDsSeparateFromCustomFilesNamedMDAndTXT() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        try Data("custom markdown".utf8).write(
            to: templatesDirectory.appendingPathComponent("md")
        )
        try Data("custom text".utf8).write(
            to: templatesDirectory.appendingPathComponent("txt")
        )

        let executor = makeExecutor(root: root, templatesDirectory: templatesDirectory)

        let builtInMD = try executor.createFile(destination: destination, templateID: "md")
        XCTAssertEqual(builtInMD.lastPathComponent, "Untitled.md")
        XCTAssertEqual(try Data(contentsOf: builtInMD), Data())

        let builtInTXT = try executor.createFile(destination: destination, templateID: "txt")
        XCTAssertEqual(builtInTXT.lastPathComponent, "Untitled.txt")
        XCTAssertEqual(try Data(contentsOf: builtInTXT), Data())

        let customMD = try executor.createFile(destination: destination, templateID: "custom:md")
        XCTAssertEqual(customMD.lastPathComponent, "md")
        XCTAssertEqual(try Data(contentsOf: customMD), Data("custom markdown".utf8))

        let customTXT = try executor.createFile(destination: destination, templateID: "custom:txt")
        XCTAssertEqual(customTXT.lastPathComponent, "txt")
        XCTAssertEqual(try Data(contentsOf: customTXT), Data("custom text".utf8))
    }

    func testCreateFileRejectsNonDirectoryAndMissingDestinations() throws {
        let root = try makeTempDirectory()
        let file = root.appendingPathComponent("plain.txt")
        try Data().write(to: file)
        let missingDirectory = root.appendingPathComponent("Missing", isDirectory: true)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        do {
            _ = try executor.createFile(destination: file, templateID: "md")
            XCTFail("Expected destinationNotDirectory")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotDirectory)
        }

        do {
            _ = try executor.createFile(destination: missingDirectory, templateID: "md")
            XCTFail("Expected destinationNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotFound)
        }

        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileThrowsForUnknownTemplateWithoutCreatingFile() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        do {
            _ = try executor.createFile(destination: destination, templateID: "missing-template")
            XCTFail("Expected templateNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(contents.isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRequiresExactIDMatchForCustomPrefixedTemplateID() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let literalPrefixContent = Data("literal custom:Note bytes\n".utf8)
        try literalPrefixContent.write(
            to: templatesDirectory.appendingPathComponent("custom:Note")
        )

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory
        )

        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Note")
            XCTFail("Expected templateNotFound for missing custom:Note")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
        }

        let contentsAfterFailure = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(contentsAfterFailure.isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)

        let created = try executor.createFile(
            destination: destination,
            templateID: "custom:custom:Note"
        )
        XCTAssertEqual(created.lastPathComponent, "custom:Note")
        XCTAssertEqual(try Data(contentsOf: created), literalPrefixContent)
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFilePreservesBuiltInAndLegacyShortNameLookupAlongsideExactCustomMatching() throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let templatesDirectory = root.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)

        let legacyContent = Data("legacy short name content\n".utf8)
        try legacyContent.write(to: templatesDirectory.appendingPathComponent("Brief.md"))

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory
        )

        let builtInTxt = try executor.createFile(destination: destination, templateID: ".txt")
        XCTAssertEqual(builtInTxt.lastPathComponent, "Untitled.txt")
        XCTAssertEqual(try Data(contentsOf: builtInTxt), Data())

        let builtInMd = try executor.createFile(destination: destination, templateID: "md")
        XCTAssertEqual(builtInMd.lastPathComponent, "Untitled.md")
        XCTAssertEqual(try Data(contentsOf: builtInMd), Data())

        let legacyCustom = try executor.createFile(destination: destination, templateID: "Brief.md")
        XCTAssertEqual(legacyCustom.lastPathComponent, "Brief.md")
        XCTAssertEqual(try Data(contentsOf: legacyCustom), legacyContent)

        do {
            _ = try executor.createFile(destination: destination, templateID: "custom:Untitled.txt")
            XCTFail("Expected templateNotFound for missing custom:Untitled.txt")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
        }

        XCTAssertEqual(revealer.revealedBatches, [[builtInTxt], [builtInMd], [legacyCustom]])
    }

    // MARK: - execute IPC boundaries

    func testExecuteIgnoresCopyPathCommand() async throws {
        let root = try makeTempDirectory()
        let launcher = FakeAppLauncher()
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(launcher: launcher, revealer: revealer, root: root)

        let command = KontextCommand(
            action: .copyPath,
            targets: [URL(fileURLWithPath: "/nonexistent/path/ignored.txt")],
            token: String(repeating: "a", count: 64)
        )
        let outcome = await executor.execute(command)

        XCTAssertEqual(outcome, .ignored)
        XCTAssertTrue(launcher.calls.isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testExecuteCreateFileRejectsMultipleTargetsWithoutCreatingFile() async throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        let command = KontextCommand(
            action: .createFile,
            targets: [
                destination,
                root.appendingPathComponent("NonExistentExtraTarget")
            ],
            templateID: "md",
            token: String(repeating: "a", count: 64)
        )
        let outcome = await executor.execute(command)

        XCTAssertEqual(outcome, .ignored)
        let contents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(contents.isEmpty, "createFile IPC must reject commands with more than one target")
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testActionExecutorErrorsExcludePrivatePathsTemplatesAndSystemStrings() async throws {
        let root = try makeTempDirectory()
        let executor = makeExecutor(root: root)

        let missingTargetMarker = "secret-missing-target"
        let missingTarget = root.appendingPathComponent("\(missingTargetMarker).txt")
        do {
            try await executor.openInVSCode(targets: [missingTarget])
            XCTFail("Expected targetNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .targetNotFound)
            assertErrorExcludesMarker(error, marker: missingTargetMarker)
        }

        let missingDestMarker = "secret-missing-dest"
        let missingDest = root.appendingPathComponent(missingDestMarker, isDirectory: true)
        do {
            _ = try executor.createFile(destination: missingDest, templateID: "md")
            XCTFail("Expected destinationNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotFound)
            assertErrorExcludesMarker(error, marker: missingDestMarker)
        }

        let fileDestMarker = "secret-file-dest"
        let fileDest = root.appendingPathComponent("\(fileDestMarker).txt")
        try Data().write(to: fileDest)
        do {
            _ = try executor.createFile(destination: fileDest, templateID: "md")
            XCTFail("Expected destinationNotDirectory")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotDirectory)
            assertErrorExcludesMarker(error, marker: fileDestMarker)
        }

        let validDest = root.appendingPathComponent("ValidDest", isDirectory: true)
        try FileManager.default.createDirectory(at: validDest, withIntermediateDirectories: true)
        let templateMarker = "secret-private-template.md"
        do {
            _ = try executor.createFile(destination: validDest, templateID: templateMarker)
            XCTFail("Expected templateNotFound")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
            assertErrorExcludesMarker(error, marker: templateMarker)
        }

        let readOnlyMarker = "secret-readonly-dest"
        let readOnlyDest = root.appendingPathComponent(readOnlyMarker, isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDest, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDest.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDest.path)
        }
        do {
            _ = try executor.createFile(destination: readOnlyDest, templateID: "txt")
            XCTFail("Expected creationFailed")
        } catch {
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
            assertErrorExcludesMarker(error, marker: readOnlyMarker)
            assertErrorExcludesMarker(error, marker: "Untitled.txt")
        }

        let launchError: Error = ActionExecutorError.launchFailed
        XCTAssertEqual(launchError as? ActionExecutorError, .launchFailed)
        XCTAssertNotEqual(ActionExecutorError.launchFailed, .creationFailed)
    }

    func testExecuteReportsTypedOutcomesForFailuresAndSuccess() async throws {
        let root = try makeTempDirectory()
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let token = String(repeating: "a", count: 64)

        let missingVSCodeExecutor = makeExecutor(locator: FakeVSCodeLocator(url: nil), root: root)
        let vsCodeMissingOutcome = await missingVSCodeExecutor.execute(
            KontextCommand(action: .openInVSCode, targets: [destination], token: token)
        )
        XCTAssertEqual(vsCodeMissingOutcome, .failed(.vsCodeNotInstalled))

        let failingLauncher = FakeAppLauncher(
            error: ActionExecutorError.launchFailed
        )
        let launchFailExecutor = makeExecutor(launcher: failingLauncher, root: root)
        let launchFailOutcome = await launchFailExecutor.execute(
            KontextCommand(action: .openInVSCode, targets: [destination], token: token)
        )
        XCTAssertEqual(launchFailOutcome, .failed(.vsCodeLaunchFailed))

        let missingTemplateOutcome = await launchFailExecutor.execute(
            KontextCommand(
                action: .createFile,
                targets: [destination],
                templateID: "missing-secret-template",
                token: token
            )
        )
        XCTAssertEqual(missingTemplateOutcome, .failed(.templateNotFound))

        let readOnlyDir = root.appendingPathComponent("ReadOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        let writeFailOutcome = await launchFailExecutor.execute(
            KontextCommand(action: .createFile, targets: [readOnlyDir], templateID: "txt", token: token)
        )
        XCTAssertEqual(writeFailOutcome, .failed(.fileCreationFailed))

        let successOutcome = await launchFailExecutor.execute(
            KontextCommand(action: .createFile, targets: [destination], templateID: "txt", token: token)
        )
        XCTAssertEqual(successOutcome, .succeeded)
    }

    // MARK: - Helpers

    private func assertErrorExcludesMarker(
        _ error: Error,
        marker: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(String(describing: error).contains(marker), "String(describing:) leaked marker", file: file, line: line)
        XCTAssertFalse(String(reflecting: error).contains(marker), "String(reflecting:) leaked marker", file: file, line: line)
        XCTAssertFalse(error.localizedDescription.contains(marker), "localizedDescription leaked marker", file: file, line: line)
    }

    private func makeExecutor(
        locator: any VSCodeLocating = FakeVSCodeLocator(
            url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
        ),
        launcher: FakeAppLauncher = FakeAppLauncher(),
        revealer: FakeFileRevealer = FakeFileRevealer(),
        root: URL? = nil,
        templatesDirectory: URL? = nil,
        fileManager: FileManager = .default,
        templateCatalog: (any TemplateCatalogProviding)? = nil,
        beforeCreateCandidate: @escaping @Sendable (URL) -> Void = { _ in },
        writeChunk: @escaping @Sendable (Int32, UnsafeRawPointer, Int) -> Int = { fd, buffer, count in
            Darwin.write(fd, buffer, count)
        }
    ) -> ActionExecutor {
        let base = root ?? FileManager.default.temporaryDirectory
        let templatesURL = templatesDirectory ?? base.appendingPathComponent("Templates", isDirectory: true)
        return ActionExecutor(
            vsCodeLocator: locator,
            launcher: launcher,
            fileRevealer: revealer,
            fileManager: fileManager,
            templateCatalog: templateCatalog ?? SystemTemplateCatalog(fileManager: fileManager),
            templatesDirectoryURL: templatesURL,
            beforeCreateCandidate: beforeCreateCandidate,
            writeChunk: writeChunk
        )
    }
}

private struct LaunchCall: Equatable, Sendable {
    let bundleIdentifier: String
    let applicationURL: URL
    let targetURLs: [URL]
}

private final class FakeAppLauncher: ExternalAppLaunching, @unchecked Sendable {
    private let mutex = NSLock()
    private var recordedCalls: [LaunchCall] = []
    private let launchError: Error?

    init(error: Error? = nil) {
        self.launchError = error
    }

    var calls: [LaunchCall] {
        mutex.lock()
        defer { mutex.unlock() }
        return recordedCalls
    }

    func launchVSCode(
        bundleIdentifier: String,
        applicationURL: URL,
        targetURLs: [URL]
    ) async throws {
        record(
            LaunchCall(
                bundleIdentifier: bundleIdentifier,
                applicationURL: applicationURL,
                targetURLs: targetURLs
            )
        )
        if let launchError {
            throw launchError
        }
    }

    private func record(_ call: LaunchCall) {
        mutex.lock()
        recordedCalls.append(call)
        mutex.unlock()
    }
}

private final class FakeFileRevealer: FileRevealing, @unchecked Sendable {
    private let mutex = NSLock()
    private var recordedBatches: [[URL]] = []

    var revealedBatches: [[URL]] {
        mutex.lock()
        defer { mutex.unlock() }
        return recordedBatches
    }

    func reveal(_ urls: [URL]) {
        mutex.lock()
        recordedBatches.append(urls)
        mutex.unlock()
    }
}

private final class ForcedCollisionInjector: @unchecked Sendable {
    private let lock = NSLock()
    private let maxCollisions: Int
    private var recordedURLs: [URL] = []

    init(maxCollisions: Int) {
        self.maxCollisions = maxCollisions
    }

    var simulatedCollisionURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return recordedURLs
    }

    var collisionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedURLs.count
    }

    func maybeCollide(at candidate: URL) {
        lock.lock()
        let shouldCollide = recordedURLs.count < maxCollisions
        if shouldCollide {
            recordedURLs.append(candidate)
        }
        lock.unlock()

        if shouldCollide {
            try? Data("concurrent creator".utf8).write(to: candidate, options: .withoutOverwriting)
        }
    }
}

private final class FailingWriteInjector: @unchecked Sendable {
    private let lock = NSLock()
    private let failOnCall: Int
    private let errorCode: Int32
    private var calls = 0

    init(failOnCall: Int, errorCode: Int32) {
        self.failOnCall = failOnCall
        self.errorCode = errorCode
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func write(fd: Int32, buffer: UnsafeRawPointer, count: Int) -> Int {
        lock.lock()
        calls += 1
        let currentCall = calls
        lock.unlock()

        if currentCall >= failOnCall {
            errno = errorCode
            return -1
        }
        return Darwin.write(fd, buffer, count)
    }
}

private final class SwappingTemplateCatalog: TemplateCatalogProviding, @unchecked Sendable {
    private let onLoad: @Sendable () -> Void

    init(onLoad: @escaping @Sendable () -> Void) {
        self.onLoad = onLoad
    }

    func templates(in directory: URL) -> [FileTemplate] {
        let loaded = FileTemplateCatalog.loadTemplates(templatesDirectory: directory)
        onLoad()
        return loaded
    }
}

private final class ConcurrentCreationResults: @unchecked Sendable {
    private let lock = NSLock()
    private var successes: [URL] = []
    private var recordedFailures: [Error] = []

    func recordSuccess(_ url: URL) {
        lock.lock()
        successes.append(url)
        lock.unlock()
    }

    func recordFailure(_ error: Error) {
        lock.lock()
        recordedFailures.append(error)
        lock.unlock()
    }

    var createdURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return successes
    }

    var failures: [Error] {
        lock.lock()
        defer { lock.unlock() }
        return recordedFailures
    }
}
