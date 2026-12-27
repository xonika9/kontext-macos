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

        XCTAssertEqual(writeTracker.callCount, 2)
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

        let readOnlyDir = try makeDirectory("ReadOnly", in: root)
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

    func testSystemExternalAppLauncherTimesOutAndTerminatesHangingOpenProcess() async throws {
        let root = try makeTempDirectory(prefix: "KontextOpenTimeout")
        let hangingScript = root.appendingPathComponent("hang-open.sh")
        let script = "#!/bin/sh\nsleep 10\n"
        try Data(script.utf8).write(to: hangingScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hangingScript.path)

        let launcher = SystemExternalAppLauncher(
            openExecutableURL: hangingScript,
            openTimeout: 0.1,
            killGracePeriod: 0.1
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
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.0)
    }

    // MARK: - Helpers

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
        }
    ) -> ActionExecutor {
        ActionExecutor(
            vsCodeLocator: locator,
            launcher: launcher,
            fileRevealer: revealer,
            templateCatalog: templateCatalog,
            templatesDirectoryURL: templatesDirectory
                ?? root.appendingPathComponent("Templates", isDirectory: true),
            beforeCreateCandidate: beforeCreateCandidate,
            writeChunk: writeChunk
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
