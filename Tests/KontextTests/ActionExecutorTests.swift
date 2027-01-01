import Darwin
import Foundation
import KontextCore
import XCTest
@testable import Kontext

final class ActionExecutorTests: XCTestCase {
    // MARK: - openInVSCode

    func testOpenInVSCodeLaunchesFrontmostWithBundleIdentifierAndAllExistingTargets() async throws {
        let root = try makeTempDirectory()
        let folder = try makeDirectory("Project", in: root)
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
        let destination = try makeDirectory("Destination", in: root)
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
        let freshDirectory = try makeDirectory("Fresh", in: root)
        let first = try originalCreator.createFile(destination: freshDirectory, templateID: "md")
        XCTAssertEqual(first.lastPathComponent, "Untitled.md")
        XCTAssertEqual(try Data(contentsOf: first), Data())
    }

    func testCreateFileCopiesCustomTemplateContentAndAvoidsCollision() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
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
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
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
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)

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
        let destination = try makeDirectory("Destination", in: root)
        let preExisting = destination.appendingPathComponent("Report.bin")
        try Data("pre-existing".utf8).write(to: preExisting)

        let templatesDirectory = try makeDirectory("Templates", in: root)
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
        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Report.bin"),
            "Expected creationFailed on write error"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPartial.path))
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Report.bin"])
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRejectsTemplateSwappedForSymlinkWithoutCreatingOrRevealing() throws {
        let root = try makeTempDirectory()
        let outsideSecret = root.appendingPathComponent("Secret.txt")
        try Data("do not copy".utf8).write(to: outsideSecret)

        try assertSwappedTemplateIsRejected(in: root) { templateURL in
            try? FileManager.default.createSymbolicLink(at: templateURL, withDestinationURL: outsideSecret)
        }
    }

    func testCreateFileRejectsTemplateSwappedForDirectoryWithoutCreatingOrRevealing() throws {
        try assertSwappedTemplateIsRejected(in: makeTempDirectory()) { templateURL in
            try? FileManager.default.createDirectory(at: templateURL, withIntermediateDirectories: true)
        }
    }

    func testCreateFileRejectsTemplateSwappedForFIFOWithoutHangingCreatingOrRevealing() throws {
        let root = try makeTempDirectory()
        let start = Date()
        try assertSwappedTemplateIsRejected(in: root) { templateURL in
            _ = templateURL.path.withCString { Darwin.mkfifo($0, 0o600) }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "Opening a FIFO template must not hang")
    }

    func testCreateFileContinuesNumberingBeyond100AndFillsGaps() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)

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
        let destination = try makeDirectory("Destination", in: root)

        let collider = ForcedCollisionInjector(maxCollisions: .max)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            beforeCreateCandidate: { candidate in
                collider.maybeCollide(at: candidate)
            }
        )

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "txt"),
            "Expected creationFailed after bounded collision retries"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }

        XCTAssertEqual(collider.collisionCount, 101)
        for url in collider.simulatedCollisionURLs {
            XCTAssertEqual(try Data(contentsOf: url), Data("concurrent creator".utf8))
        }
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileNeverOverwritesExistingOrConcurrentlyCreatedFiles() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let existing = destination.appendingPathComponent("Untitled.txt")
        try Data("existing".utf8).write(to: existing)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)
        let created = LockedTestState<[URL]>([])
        let failures = LockedTestState<[Error]>([])

        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                let url = try executor.createFile(destination: destination, templateID: "txt")
                created.withLock { $0.append(url) }
            } catch {
                failures.withLock { $0.append(error) }
            }
        }

        XCTAssertTrue(failures.value.isEmpty)
        let createdURLs = created.value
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
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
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

        let secondCustomMD = try executor.createFile(destination: destination, templateID: "custom:md")
        XCTAssertEqual(secondCustomMD.lastPathComponent, "md 2")
        XCTAssertEqual(try Data(contentsOf: secondCustomMD), Data("custom markdown".utf8))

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

        XCTAssertThrowsError(
            try executor.createFile(destination: file, templateID: "md"),
            "Expected destinationNotDirectory"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotDirectory)
        }

        XCTAssertThrowsError(
            try executor.createFile(destination: missingDirectory, templateID: "md"),
            "Expected destinationNotFound"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotFound)
        }

        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileThrowsForUnknownTemplateWithoutCreatingFile() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(revealer: revealer, root: root)

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "missing-template"),
            "Expected templateNotFound"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertTrue(contents.isEmpty)
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileRequiresExactIDMatchForCustomPrefixedTemplateID() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)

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

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Note"),
            "Expected templateNotFound for missing custom:Note"
        ) { error in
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
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)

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

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Untitled.txt"),
            "Expected templateNotFound for missing custom:Untitled.txt"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
        }

        XCTAssertEqual(revealer.revealedBatches, [[builtInTxt], [builtInMd], [legacyCustom]])
    }

    func testCreateFileCopiesIntoHiddenTempThenPublishesAtomicallyWith0644Permissions() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Atomic.bin")
        let templateContent = Data(repeating: 0x5A, count: 128 * 1024)
        try templateContent.write(to: templateURL)

        let observedNames = LockedTestState<[String]>([])
        let executor = makeExecutor(
            root: root,
            templatesDirectory: templatesDirectory,
            writeChunk: { fd, buffer, count in
                if observedNames.value.isEmpty {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
                    observedNames.withLock { $0 = names }
                }
                return Darwin.write(fd, buffer, count)
            }
        )

        let created = try executor.createFile(
            destination: destination,
            templateID: "custom:Atomic.bin"
        )

        let namesDuringCopy = observedNames.value
        XCTAssertEqual(namesDuringCopy.count, 1)
        XCTAssertTrue(namesDuringCopy[0].hasPrefix(".kontext-new-"))
        XCTAssertTrue(namesDuringCopy[0].hasSuffix(".tmp"))
        XCTAssertFalse(namesDuringCopy.contains("Atomic.bin"))
        XCTAssertEqual(created.lastPathComponent, "Atomic.bin")
        XCTAssertEqual(try Data(contentsOf: created), templateContent)
        XCTAssertEqual(try posixPermissions(at: created), 0o644)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: destination.path),
            ["Atomic.bin"]
        )
    }

    func testCreateFileFallsBackToExclusiveOpenForBuiltInTemplateWhenRenameAndLinkReturnENOTSUP() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let preExisting = destination.appendingPathComponent("Untitled.md")
        try Data("pre-existing".utf8).write(to: preExisting)

        let renameCalls = LockedTestState(0)
        let linkCalls = LockedTestState(0)
        let collider = ForcedCollisionInjector(maxCollisions: 1)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            beforeCreateCandidate: { candidate in
                collider.maybeCollide(at: candidate)
            },
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in
                    renameCalls.withLock { $0 += 1 }
                    return ENOTSUP
                },
                link: { _, _, _ in
                    linkCalls.withLock { $0 += 1 }
                    return ENOTSUP
                }
            )
        )

        let created = try executor.createFile(destination: destination, templateID: "md")

        XCTAssertEqual(renameCalls.value, 1)
        XCTAssertEqual(linkCalls.value, 1)
        XCTAssertEqual(collider.collisionCount, 1)
        XCTAssertEqual(created.lastPathComponent, "Untitled 3.md")
        XCTAssertEqual(try Data(contentsOf: created), Data())
        XCTAssertEqual(try posixPermissions(at: created), 0o644)
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Untitled 2.md")),
            Data("concurrent creator".utf8)
        )
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)),
            ["Untitled.md", "Untitled 2.md", "Untitled 3.md"]
        )
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFileFallsBackToExclusiveOpenForCustomTemplateCopiesExactBytesAndCleansStagingTemp() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Payload.bin")
        let bytes = (0..<(150 * 1024)).map { UInt8(($0 &* 31 &+ 17) & 0xFF) }
        let templateContent = Data(bytes)
        try templateContent.write(to: templateURL)

        let renameCalls = LockedTestState(0)
        let linkCalls = LockedTestState(0)
        let collider = ForcedCollisionInjector(maxCollisions: 1)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            beforeCreateCandidate: { candidate in
                collider.maybeCollide(at: candidate)
            },
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in
                    renameCalls.withLock { $0 += 1 }
                    return ENOTSUP
                },
                link: { _, _, _ in
                    linkCalls.withLock { $0 += 1 }
                    return ENOTSUP
                }
            )
        )

        let created = try executor.createFile(destination: destination, templateID: "custom:Payload.bin")

        XCTAssertEqual(renameCalls.value, 1)
        XCTAssertEqual(linkCalls.value, 1)
        XCTAssertEqual(collider.collisionCount, 1)
        XCTAssertEqual(created.lastPathComponent, "Payload 2.bin")
        XCTAssertEqual(try Data(contentsOf: created), templateContent)
        XCTAssertEqual(try posixPermissions(at: created), 0o644)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Payload.bin")),
            Data("concurrent creator".utf8)
        )
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)),
            ["Payload.bin", "Payload 2.bin"]
        )
        XCTAssertEqual(revealer.revealedBatches, [[created]])
    }

    func testCreateFileFallbackCleansUpPartialFileOnWriteFailure() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let preExisting = destination.appendingPathComponent("Report.bin")
        try Data("pre-existing".utf8).write(to: preExisting)

        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Report.bin")
        let templateContent = Data(repeating: 0xAB, count: 128 * 1024)
        try templateContent.write(to: templateURL)

        let fallbackStarted = LockedTestState(false)
        let fallbackWrites = LockedTestState(0)
        let sawPartialOnDisk = LockedTestState(false)
        let expectedPartial = destination.appendingPathComponent("Report 2.bin")
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            writeChunk: { fd, buffer, count in
                if fallbackStarted.value {
                    let callNumber = fallbackWrites.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    if callNumber == 2 {
                        if FileManager.default.fileExists(atPath: expectedPartial.path) {
                            sawPartialOnDisk.withLock { $0 = true }
                        }
                        errno = ENOSPC
                        return -1
                    }
                }
                return Darwin.write(fd, buffer, count)
            },
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { _, _, _ in
                    fallbackStarted.withLock { $0 = true }
                    return ENOTSUP
                }
            )
        )

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Report.bin"),
            "Expected creationFailed on fallback write error"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }

        XCTAssertTrue(sawPartialOnDisk.value, "Test must exercise cleanup after a partial destination file exists")
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPartial.path))
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Report.bin"])
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileFallbackCleansUpPartialFileOnTaskCancellation() async throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let preExisting = destination.appendingPathComponent("Notes.bin")
        try Data("pre-existing".utf8).write(to: preExisting)

        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Notes.bin")
        let templateContent = Data(repeating: 0xCD, count: 128 * 1024)
        try templateContent.write(to: templateURL)

        let fallbackStarted = LockedTestState(false)
        let fallbackWrites = LockedTestState(0)
        let sawPartialOnDisk = LockedTestState(false)
        let expectedPartial = destination.appendingPathComponent("Notes 2.bin")
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            writeChunk: { fd, buffer, count in
                let written = Darwin.write(fd, buffer, count)
                if fallbackStarted.value {
                    let callNumber = fallbackWrites.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    if callNumber == 1 {
                        if FileManager.default.fileExists(atPath: expectedPartial.path) {
                            sawPartialOnDisk.withLock { $0 = true }
                        }
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                return written
            },
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { _, _, _ in
                    fallbackStarted.withLock { $0 = true }
                    return ENOTSUP
                }
            )
        )

        let task = Task {
            try executor.createFile(destination: destination, templateID: "custom:Notes.bin")
        }

        do {
            _ = try await task.value
            XCTFail("Expected creationFailed when task is cancelled during fallback copy")
        } catch let error as ActionExecutorError {
            XCTAssertEqual(error, .creationFailed)
        }

        XCTAssertTrue(sawPartialOnDisk.value, "Test must exercise cleanup after a partial destination file exists")
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPartial.path))
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Notes.bin"])
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileDoesNotFallBackToExclusiveOpenOnNonENOTSUPErrors() throws {
        let root = try makeTempDirectory()

        let renameDeniedDir = try makeDirectory("RenameDenied", in: root)
        let linkCallsOnRenameDenied = LockedTestState(0)
        let renameDeniedExecutor = makeExecutor(
            root: root,
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in EACCES },
                link: { _, _, _ in
                    linkCallsOnRenameDenied.withLock { $0 += 1 }
                    return ENOTSUP
                }
            )
        )
        XCTAssertThrowsError(
            try renameDeniedExecutor.createFile(destination: renameDeniedDir, templateID: "txt")
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }
        XCTAssertEqual(linkCallsOnRenameDenied.value, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: renameDeniedDir.path).isEmpty)

        let linkDeniedDir = try makeDirectory("LinkDenied", in: root)
        let linkDeniedExecutor = makeExecutor(
            root: root,
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { _, _, _ in EACCES }
            )
        )
        XCTAssertThrowsError(
            try linkDeniedExecutor.createFile(destination: linkDeniedDir, templateID: "txt")
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: linkDeniedDir.path).isEmpty)

        let linkFallbackDir = try makeDirectory("LinkFallback", in: root)
        let linkCalls = LockedTestState(0)
        let linkFallbackExecutor = makeExecutor(
            root: root,
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { directoryFD, fromPath, toPath in
                    linkCalls.withLock { $0 += 1 }
                    return ActionExecutor.ExclusiveFilePublisher.system.link(directoryFD, fromPath, toPath)
                }
            )
        )
        let createdViaLink = try linkFallbackExecutor.createFile(
            destination: linkFallbackDir,
            templateID: "txt"
        )
        XCTAssertEqual(linkCalls.value, 1)
        XCTAssertEqual(createdViaLink.lastPathComponent, "Untitled.txt")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: linkFallbackDir.path),
            ["Untitled.txt"]
        )
    }

    func testCreateFileFallbackFlushFailureCleansUpPartialFileWhileDescriptorIsOpen() throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let preExisting = destination.appendingPathComponent("Flush.bin")
        try Data("pre-existing".utf8).write(to: preExisting)

        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Flush.bin")
        try Data(repeating: 0xEF, count: 64 * 1024).write(to: templateURL)

        let expectedPartial = destination.appendingPathComponent("Flush 2.bin")
        let syncObservedOpenMatchingFD = LockedTestState(false)
        let commitCloseCalled = LockedTestState(false)
        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { _, _, _ in ENOTSUP },
                syncFile: { fd in
                    var fdStat = stat()
                    var pathStat = stat()
                    let fdOpen = Darwin.fcntl(fd, F_GETFD) != -1
                    let fdStatOK = Darwin.fstat(fd, &fdStat) == 0
                    let pathStatOK = expectedPartial.path.withCString { Darwin.lstat($0, &pathStat) == 0 }
                    if fdOpen,
                       fdStatOK,
                       pathStatOK,
                       fdStat.st_dev == pathStat.st_dev,
                       fdStat.st_ino == pathStat.st_ino {
                        syncObservedOpenMatchingFD.withLock { $0 = true }
                    }
                    return EIO
                },
                closeFile: { fd in
                    commitCloseCalled.withLock { $0 = true }
                    return ActionExecutor.ExclusiveFilePublisher.systemCloseFile(fd)
                }
            )
        )

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Flush.bin"),
            "Expected creationFailed when fsync fails during fallback"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }

        XCTAssertTrue(
            syncObservedOpenMatchingFD.value,
            "fsync must run while destinationFD is still open and pinning the created file"
        )
        XCTAssertFalse(commitCloseCalled.value)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPartial.path))
        XCTAssertEqual(try Data(contentsOf: preExisting), Data("pre-existing".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Flush.bin"])
        XCTAssertTrue(revealer.revealedBatches.isEmpty)
    }

    func testCreateFileFallbackCloseFailureDoesNotUnlinkAfterDescriptorIsClosedAndIgnoresUnsupportedSync() throws {
        let root = try makeTempDirectory()

        let closeFailDir = try makeDirectory("CloseFail", in: root)
        let revealer = FakeFileRevealer()
        let closeClosedFD = LockedTestState(false)
        let closeFailExecutor = makeExecutor(
            revealer: revealer,
            root: root,
            exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                renameExclusive: { _, _, _ in ENOTSUP },
                link: { _, _, _ in ENOTSUP },
                syncFile: { _ in 0 },
                closeFile: { fd in
                    _ = Darwin.close(fd)
                    if Darwin.fcntl(fd, F_GETFD) == -1 && errno == EBADF {
                        closeClosedFD.withLock { $0 = true }
                    }
                    return EIO
                }
            )
        )

        XCTAssertThrowsError(
            try closeFailExecutor.createFile(destination: closeFailDir, templateID: "txt"),
            "Expected creationFailed when close fails during fallback"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
        }
        XCTAssertTrue(closeClosedFD.value)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: closeFailDir.path),
            ["Untitled.txt"],
            "Cleanup must not unlink the path after destinationFD is already closed"
        )
        XCTAssertTrue(revealer.revealedBatches.isEmpty)

        for unsupportedSyncError in [ENOTSUP, EINVAL] {
            let syncUnsupportedDir = try makeDirectory("SyncUnsupported-\(unsupportedSyncError)", in: root)
            let syncUnsupportedExecutor = makeExecutor(
                root: root,
                exclusivePublisher: ActionExecutor.ExclusiveFilePublisher(
                    renameExclusive: { _, _, _ in ENOTSUP },
                    link: { _, _, _ in ENOTSUP },
                    syncFile: { _ in unsupportedSyncError }
                )
            )
            let created = try syncUnsupportedExecutor.createFile(
                destination: syncUnsupportedDir,
                templateID: "txt"
            )
            XCTAssertEqual(created.lastPathComponent, "Untitled.txt")
            XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))
        }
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
        let destination = try makeDirectory("Destination", in: root)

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
        XCTAssertThrowsError(
            try executor.createFile(destination: missingDest, templateID: "md"),
            "Expected destinationNotFound"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotFound)
            assertErrorExcludesMarker(error, marker: missingDestMarker)
        }

        let fileDestMarker = "secret-file-dest"
        let fileDest = root.appendingPathComponent("\(fileDestMarker).txt")
        try Data().write(to: fileDest)
        XCTAssertThrowsError(
            try executor.createFile(destination: fileDest, templateID: "md"),
            "Expected destinationNotDirectory"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .destinationNotDirectory)
            assertErrorExcludesMarker(error, marker: fileDestMarker)
        }

        let validDest = try makeDirectory("ValidDest", in: root)
        let templateMarker = "secret-private-template.md"
        XCTAssertThrowsError(
            try executor.createFile(destination: validDest, templateID: templateMarker),
            "Expected templateNotFound"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .templateNotFound)
            assertErrorExcludesMarker(error, marker: templateMarker)
        }

        let readOnlyMarker = "secret-readonly-dest"
        let readOnlyDest = try makeDirectory(readOnlyMarker, in: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDest.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDest.path)
        }
        XCTAssertThrowsError(
            try executor.createFile(destination: readOnlyDest, templateID: "txt"),
            "Expected creationFailed"
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed)
            assertErrorExcludesMarker(error, marker: readOnlyMarker)
            assertErrorExcludesMarker(error, marker: "Untitled.txt")
        }
    }

    func testExecuteReportsTypedOutcomesForFailuresAndSuccess() async throws {
        let root = try makeTempDirectory()
        let destination = try makeDirectory("Destination", in: root)
        let token = String(repeating: "a", count: 64)
        let launchFailExecutor = makeExecutor(launcher: FakeAppLauncher(error: ActionExecutorError.launchFailed), root: root)
        let openCommand = KontextCommand(action: .openInVSCode, targets: [destination], token: token)
        let createCommand = KontextCommand(action: .createFile, targets: [destination], templateID: "txt", token: token)

        let missingVSCodeExecutor = makeExecutor(locator: FakeVSCodeLocator(url: nil), root: root)
        let outcomes: [(String, ActionExecutionOutcome)] = [
            ("vsCodeNotInstalled", await missingVSCodeExecutor.execute(openCommand)),
            ("vsCodeLaunchFailed", await launchFailExecutor.execute(openCommand)),
            (
                "templateNotFound",
                await launchFailExecutor.execute(
                    KontextCommand(
                        action: .createFile,
                        targets: [destination],
                        templateID: "missing-secret-template",
                        token: token
                    )
                )
            )
        ]
        XCTAssertEqual(outcomes[0].1, .failed(.vsCodeNotInstalled))
        XCTAssertEqual(outcomes[1].1, .failed(.vsCodeLaunchFailed))
        XCTAssertEqual(outcomes[2].1, .failed(.templateNotFound))

        let readOnlyDir = try makeDirectory("ReadOnly", in: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        let writeFailOutcome = await launchFailExecutor.execute(
            KontextCommand(action: .createFile, targets: [readOnlyDir], templateID: "txt", token: token)
        )
        XCTAssertEqual(writeFailOutcome, .failed(.fileCreationFailed))
        let successOutcome = await launchFailExecutor.execute(createCommand)
        XCTAssertEqual(successOutcome, .succeeded)
    }

    func testSystemExternalAppLauncherTimesOutAndTerminatesHangingOpenProcess() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenTimeout")
        let pidFile = root.appendingPathComponent("child.pid")
        defer { killRecordedPIDIfAlive(at: pidFile) }

        let hangingScript = try makeExecutableScript(
            named: "hang-open.sh",
            in: root,
            body: """
            #!/bin/sh
            \(atomicWriteCommand("\"$$\"", to: pidFile))
            exec /bin/sleep 30
            """
        )

        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: hangingScript,
            openTimeout: 1.0,
            killGracePeriod: 0.25,
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )
        let started = Date()
        do {
            try await launcher.launchVSCode(
                bundleIdentifier: "com.microsoft.VSCode",
                applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                targetURLs: [root]
            )
            XCTFail("Expected launchFailed on open timeout")
        } catch let error as ActionExecutorError {
            XCTAssertEqual(error, .launchFailed)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 8.0)
        XCTAssertFalse(fallbackCalled.value, "Timeout must not fall back to NSWorkspace")

        let childPID = try await waitForRecordedPID(at: pidFile, timeout: 3.0)
        await assertProcessExited(childPID)
    }

    func testSystemExternalAppLauncherEscalatesToSIGKILLWhenChildIgnoresSIGTERM() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenSIGKILL")
        let pidFile = root.appendingPathComponent("child.pid")
        defer { killRecordedPIDIfAlive(at: pidFile) }

        let stubbornScript = try makeExecutableScript(
            named: "ignore-sigterm.sh",
            in: root,
            body: """
            #!/bin/sh
            trap '' TERM
            \(atomicWriteCommand("\"$$\"", to: pidFile))
            exec /bin/sleep 30
            """
        )

        let openTimeout: TimeInterval = 1.0
        let killGracePeriod: TimeInterval = 0.4
        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: stubbornScript,
            openTimeout: openTimeout,
            killGracePeriod: killGracePeriod,
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )
        let started = Date()
        do {
            try await launcher.launchVSCode(
                bundleIdentifier: "com.microsoft.VSCode",
                applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                targetURLs: [root]
            )
            XCTFail("Expected launchFailed after SIGKILL escalation")
        } catch let error as ActionExecutorError {
            XCTAssertEqual(error, .launchFailed)
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(
            elapsed,
            openTimeout + killGracePeriod - 0.1,
            "Launcher must wait for killGracePeriod before SIGKILL"
        )
        XCTAssertLessThan(elapsed, 8.0)
        XCTAssertFalse(fallbackCalled.value, "Timeout must not fall back to NSWorkspace")

        let childPID = try await waitForRecordedPID(at: pidFile, timeout: 3.0)
        await assertProcessExited(childPID)
    }

    func testSystemExternalAppLauncherExitsPromptlyAfterSIGTERMAndCancelsSIGKILLGraceTimer() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenSIGTERM")
        let pidFile = root.appendingPathComponent("child.pid")
        let sleeperPIDFile = root.appendingPathComponent("sleeper.pid")
        let termMarkerFile = root.appendingPathComponent("term.marker")
        defer {
            killRecordedPIDIfAlive(at: pidFile)
            killRecordedPIDIfAlive(at: sleeperPIDFile)
        }

        let trapBody = "\(atomicWriteCommand("term", to: termMarkerFile, trailingNewline: false)); kill \"$sleeper\" 2>/dev/null; exit 0"
        let gracefulScript = try makeExecutableScript(
            named: "graceful-term.sh",
            in: root,
            body: """
            #!/bin/sh
            trap \(shellSingleQuoted(trapBody)) TERM
            \(atomicWriteCommand("\"$$\"", to: pidFile))
            /bin/sleep 30 &
            sleeper=$!
            \(atomicWriteCommand("\"$sleeper\"", to: sleeperPIDFile))
            wait "$sleeper"
            """
        )

        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: gracefulScript,
            openTimeout: 1.0,
            killGracePeriod: 10.0,
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )
        let started = Date()
        do {
            try await launcher.launchVSCode(
                bundleIdentifier: "com.microsoft.VSCode",
                applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                targetURLs: [root]
            )
            XCTFail("Expected launchFailed on timeout even when SIGTERM handler exits 0")
        } catch let error as ActionExecutorError {
            XCTAssertEqual(error, .launchFailed)
        }

        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(
            elapsed,
            8.0,
            "Prompt exit after SIGTERM must cancel the long killGracePeriod timer instead of waiting for it"
        )
        XCTAssertFalse(fallbackCalled.value)
        XCTAssertEqual(try String(contentsOf: termMarkerFile, encoding: .utf8), "term")

        let childPID = try await waitForRecordedPID(at: pidFile, timeout: 3.0)
        await assertProcessExited(childPID)
    }

    func testSystemExternalAppLauncherTaskCancellationTerminatesHangingChildWithoutWorkspaceFallback() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenCancel")
        let pidFile = root.appendingPathComponent("child.pid")
        defer { killRecordedPIDIfAlive(at: pidFile) }

        let hangingScript = try makeExecutableScript(
            named: "hang-cancel.sh",
            in: root,
            body: """
            #!/bin/sh
            \(atomicWriteCommand("\"$$\"", to: pidFile))
            exec /bin/sleep 30
            """
        )

        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: hangingScript,
            openTimeout: 15.0,
            killGracePeriod: 0.25,
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )

        let launchTask = Task {
            try await launcher.launchVSCode(
                bundleIdentifier: "com.microsoft.VSCode",
                applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                targetURLs: [root]
            )
        }

        let childPID = try await waitForRecordedPID(at: pidFile, timeout: 5.0)
        let cancelStarted = Date()
        launchTask.cancel()

        do {
            try await launchTask.value
            XCTFail("Expected CancellationError when launch task is cancelled")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }

        XCTAssertLessThan(
            Date().timeIntervalSince(cancelStarted),
            8.0,
            "Task cancellation must terminate the hanging child well below openTimeout"
        )
        XCTAssertFalse(fallbackCalled.value, "Task cancellation must not fall back to openViaWorkspace")
        await assertProcessExited(childPID)
    }

    func testSystemExternalAppLauncherPreCancelledTaskDoesNotSpawnChildOrCallWorkspaceFallback() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenPreCancel")
        let ranMarker = root.appendingPathComponent("ran.marker")
        let script = try makeExecutableScript(
            named: "should-not-run.sh",
            in: root,
            body: """
            #!/bin/sh
            printf ran > \(shellSingleQuoted(ranMarker.path))
            exit 0
            """
        )

        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: script,
            openTimeout: 5.0,
            killGracePeriod: 0.2,
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )

        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await launcher.launchVSCode(
                bundleIdentifier: "com.microsoft.VSCode",
                applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                targetURLs: [root]
            )
        }

        do {
            try await cancelledTask.value
            XCTFail("Expected CancellationError for pre-cancelled task")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: ranMarker.path))
        XCTAssertFalse(fallbackCalled.value)
    }

    func testSystemExternalAppLauncherVeryShortTimeoutDoesNotLeakChildProcess() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenShortTimeout")
        let fallbackCalled = LockedTestState(false)
        var pidFiles: [URL] = []
        defer {
            for pidFile in pidFiles {
                killRecordedPIDIfAlive(at: pidFile)
            }
        }

        for iteration in 0..<5 {
            let pidFile = root.appendingPathComponent("child-\(iteration).pid")
            pidFiles.append(pidFile)
            let script = try makeExecutableScript(
                named: "short-timeout-\(iteration).sh",
                in: root,
                body: """
                #!/bin/sh
                \(atomicWriteCommand("\"$$\"", to: pidFile))
                exec /bin/sleep 30
                """
            )
            let launcher = SystemExternalAppLauncher(
                openExecutableURL: script,
                openTimeout: 0.001,
                killGracePeriod: 0.1,
                workspaceFallback: { _, _, _ in
                    fallbackCalled.withLock { $0 = true }
                }
            )
            do {
                try await launcher.launchVSCode(
                    bundleIdentifier: "com.microsoft.VSCode",
                    applicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
                    targetURLs: [root]
                )
                XCTFail("Expected launchFailed on very short timeout")
            } catch let error as ActionExecutorError {
                XCTAssertEqual(error, .launchFailed)
            }
        }

        // Allow any hypothetically orphaned child enough time to start and write its PID file.
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertFalse(fallbackCalled.value)
        for pidFile in pidFiles where FileManager.default.fileExists(atPath: pidFile.path) {
            let childPID = try readRecordedPID(at: pidFile)
            await assertProcessExited(childPID)
        }
    }

    func testSystemExternalAppLauncherStripsElectronRunAsNodeAndPassesExactArguments() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenEnvAndArgs")
        let envOutput = root.appendingPathComponent("env.txt")
        let argsOutput = root.appendingPathComponent("args.txt")
        let stdinOutput = root.appendingPathComponent("stdin.txt")
        let targetOne = try makeDirectory("Project One", in: root)
        let targetTwo = root.appendingPathComponent("notes.md")
        try Data("# Notes\n".utf8).write(to: targetTwo)

        let inspectScript = try makeExecutableScript(
            named: "inspect-open.sh",
            in: root,
            body: """
            #!/bin/sh
            printf 'ELECTRON_RUN_AS_NODE=%s\n' "${ELECTRON_RUN_AS_NODE+SET}" > \(shellSingleQuoted(envOutput.path))
            printf 'KONTEXT_TEST_MARKER=%s\n' "${KONTEXT_TEST_MARKER:-}" >> \(shellSingleQuoted(envOutput.path))
            if IFS= read -r _; then
              printf 'data\n' > \(shellSingleQuoted(stdinOutput.path))
            else
              printf 'eof\n' > \(shellSingleQuoted(stdinOutput.path))
            fi
            : > \(shellSingleQuoted(argsOutput.path))
            for arg in "$@"; do
              printf '%s\n' "$arg" >> \(shellSingleQuoted(argsOutput.path))
            done
            exit 0
            """
        )

        let fallbackCalled = LockedTestState(false)
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: inspectScript,
            openTimeout: 5.0,
            killGracePeriod: 0.2,
            environmentProvider: {
                var environment = ProcessInfo.processInfo.environment
                environment["ELECTRON_RUN_AS_NODE"] = "1"
                environment["KONTEXT_TEST_MARKER"] = "preserved"
                return environment
            },
            workspaceFallback: { _, _, _ in
                fallbackCalled.withLock { $0 = true }
            }
        )

        try await launcher.launchVSCode(
            bundleIdentifier: "com.microsoft.VSCode",
            applicationURL: root.appendingPathComponent("Visual Studio Code.app", isDirectory: true),
            targetURLs: [targetOne, targetTwo]
        )

        XCTAssertFalse(fallbackCalled.value)
        let recordedEnv = try String(contentsOf: envOutput, encoding: .utf8)
        XCTAssertEqual(
            recordedEnv,
            "ELECTRON_RUN_AS_NODE=\nKONTEXT_TEST_MARKER=preserved\n",
            "ELECTRON_RUN_AS_NODE must be stripped while preserving other environment variables"
        )
        let recordedStdin = try String(contentsOf: stdinOutput, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(recordedStdin, "eof", "Child standardInput must be redirected to /dev/null")

        let recordedArgs = try String(contentsOf: argsOutput, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
        XCTAssertEqual(
            recordedArgs,
            ["-b", "com.microsoft.VSCode", targetOne.path, targetTwo.path]
        )
    }

    func testSystemExternalAppLauncherFallsBackToWorkspaceOnNonZeroExitWithSanitizedEnvironment() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenFallback")
        let failingScript = try makeExecutableScript(
            named: "fail-open.sh",
            in: root,
            body: """
            #!/bin/sh
            exit 1
            """
        )
        let appURL = root.appendingPathComponent("Visual Studio Code.app", isDirectory: true)
        let fallbackCalls = LockedTestState<[(URL, [URL], [String: String])]>([])
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: failingScript,
            openTimeout: 5.0,
            killGracePeriod: 0.2,
            environmentProvider: {
                var environment = ProcessInfo.processInfo.environment
                environment["ELECTRON_RUN_AS_NODE"] = "1"
                return environment
            },
            workspaceFallback: { applicationURL, targetURLs, environment in
                fallbackCalls.withLock { $0.append((applicationURL, targetURLs, environment)) }
            }
        )

        try await launcher.launchVSCode(
            bundleIdentifier: "com.microsoft.VSCode",
            applicationURL: appURL,
            targetURLs: [root]
        )

        let calls = fallbackCalls.value
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, appURL)
        XCTAssertEqual(calls.first?.1, [root])
        XCTAssertNil(calls.first?.2["ELECTRON_RUN_AS_NODE"])
    }

    func testSystemExternalAppLauncherFallsBackToWorkspaceWhenOpenExecutableIsMissingWithSanitizedEnvironment() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenMissingExecutable")
        let missingExecutable = root.appendingPathComponent("does-not-exist/open")
        let appURL = root.appendingPathComponent("Visual Studio Code.app", isDirectory: true)
        let fallbackCalls = LockedTestState<[(URL, [URL], [String: String])]>([])
        let launcher = SystemExternalAppLauncher(
            openExecutableURL: missingExecutable,
            openTimeout: 5.0,
            killGracePeriod: 0.2,
            environmentProvider: {
                var environment = ProcessInfo.processInfo.environment
                environment["ELECTRON_RUN_AS_NODE"] = "1"
                environment["KONTEXT_TEST_MARKER"] = "preserved"
                return environment
            },
            workspaceFallback: { applicationURL, targetURLs, environment in
                fallbackCalls.withLock { $0.append((applicationURL, targetURLs, environment)) }
            }
        )

        try await launcher.launchVSCode(
            bundleIdentifier: "com.microsoft.VSCode",
            applicationURL: appURL,
            targetURLs: [root]
        )

        let calls = fallbackCalls.value
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, appURL)
        XCTAssertEqual(calls.first?.1, [root])
        XCTAssertNil(calls.first?.2["ELECTRON_RUN_AS_NODE"])
        XCTAssertEqual(calls.first?.2["KONTEXT_TEST_MARKER"], "preserved")
    }

    // MARK: - Helpers

    private func makeExecutableScript(named name: String, in root: URL, body: String) throws -> URL {
        let scriptURL = root.appendingPathComponent(name)
        try Data((body + "\n").utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func atomicWriteCommand(
        _ value: String,
        to fileURL: URL,
        trailingNewline: Bool = true
    ) -> String {
        let tmpURL = fileURL.appendingPathExtension("tmp")
        let format = trailingNewline ? "'%s\\n'" : "'%s'"
        return "printf \(format) \(value) > \(shellSingleQuoted(tmpURL.path)) && mv \(shellSingleQuoted(tmpURL.path)) \(shellSingleQuoted(fileURL.path))"
    }

    private func readRecordedPID(at pidFile: URL) throws -> pid_t {
        let text = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return try XCTUnwrap(pid_t(text), "Expected integer PID in \(pidFile.lastPathComponent)")
    }

    private func waitForRecordedPID(at pidFile: URL, timeout: TimeInterval) async throws -> pid_t {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = pid_t(text),
               pid > 0 {
                return pid
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for child process to record its PID")
        throw CancellationError()
    }

    private func killRecordedPIDIfAlive(at pidFile: URL) {
        for candidate in [pidFile, pidFile.appendingPathExtension("tmp")] {
            guard let text = try? String(contentsOf: candidate, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  let pid = pid_t(text),
                  pid > 0 else {
                continue
            }
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    private func assertProcessExited(
        _ pid: pid_t,
        timeout: TimeInterval = 3.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        var lastResult: Int32 = 0
        var lastError: Int32 = 0
        while true {
            lastResult = Darwin.kill(pid, 0)
            lastError = errno
            if lastResult == -1 && lastError == ESRCH {
                return
            }
            if Date() >= deadline {
                break
            }
            if (try? await Task.sleep(nanoseconds: 20_000_000)) == nil {
                break
            }
        }
        XCTAssertEqual(lastResult, -1, "Child process \(pid) must not remain alive", file: file, line: line)
        XCTAssertEqual(lastError, ESRCH, "Child process \(pid) must be gone (ESRCH)", file: file, line: line)
    }

    private func makeDirectory(_ name: String, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Replaces a listed template between catalog load and copy, as a racing process would.
    private func assertSwappedTemplateIsRejected(
        in root: URL,
        file: StaticString = #filePath,
        line: UInt = #line,
        createReplacement: @escaping @Sendable (URL) -> Void
    ) throws {
        let destination = try makeDirectory("Destination", in: root)
        let templatesDirectory = try makeDirectory("Templates", in: root)
        let templateURL = templatesDirectory.appendingPathComponent("Swap.md")
        try Data("original".utf8).write(to: templateURL)

        let revealer = FakeFileRevealer()
        let executor = makeExecutor(
            revealer: revealer,
            root: root,
            templatesDirectory: templatesDirectory,
            templateCatalog: SwappingTemplateCatalog {
                try? FileManager.default.removeItem(at: templateURL)
                createReplacement(templateURL)
            }
        )

        XCTAssertThrowsError(
            try executor.createFile(destination: destination, templateID: "custom:Swap.md"),
            file: file,
            line: line
        ) { error in
            XCTAssertEqual(error as? ActionExecutorError, .creationFailed, file: file, line: line)
        }
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty,
            file: file,
            line: line
        )
        XCTAssertTrue(revealer.revealedBatches.isEmpty, file: file, line: line)
    }

    private func makeExecutor(
        locator: any VSCodeLocating = FakeVSCodeLocator(
            url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
        ),
        launcher: FakeAppLauncher = FakeAppLauncher(),
        revealer: FakeFileRevealer = FakeFileRevealer(),
        root: URL,
        templatesDirectory: URL? = nil,
        templateCatalog: (any TemplateCatalogProviding)? = nil,
        beforeCreateCandidate: @escaping @Sendable (URL) -> Void = { _ in },
        writeChunk: @escaping @Sendable (Int32, UnsafeRawPointer, Int) -> Int = { fd, buffer, count in
            Darwin.write(fd, buffer, count)
        },
        exclusivePublisher: ActionExecutor.ExclusiveFilePublisher = .system
    ) -> ActionExecutor {
        ActionExecutor(
            vsCodeLocator: locator,
            launcher: launcher,
            fileRevealer: revealer,
            templateCatalog: templateCatalog,
            templatesDirectoryURL: templatesDirectory
                ?? root.appendingPathComponent("Templates", isDirectory: true),
            beforeCreateCandidate: beforeCreateCandidate,
            writeChunk: writeChunk,
            exclusivePublisher: exclusivePublisher
        )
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
