import Darwin
import Foundation
import ServiceManagement
import XCTest
@testable import Kontext

@MainActor
final class LoginItemControllerTests: XCTestCase {
    private let bundleIdentifier = "dev.gotacat.Kontext.test"

    private func makeService(
        in directory: URL,
        executablePath: String = "/Applications/Kontext.app/Contents/MacOS/Kontext"
    ) -> (service: LaunchAgentLoginItemService, plistURL: URL, executableURL: URL) {
        let plistURL = directory.appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        let executableURL = URL(fileURLWithPath: executablePath)
        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier
        )
        return (service, plistURL, executableURL)
    }

    private func launchAgentPlist(
        _ overrides: [String: Any] = [:],
        omitting omittedKey: String? = nil
    ) throws -> Data {
        var plist: [String: Any] = [
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        plist.merge(overrides) { _, override in override }
        if let omittedKey {
            plist[omittedKey] = nil
        }
        return try encodePlist(plist)
    }

    private func assertForeignPlistPreserved(
        data: Data,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemForeign")
        let (service, plistURL, _) = makeService(in: tempDir)
        try data.write(to: plistURL, options: .atomic)

        XCTAssertEqual(service.status, .disabled, file: file, line: line)

        XCTAssertThrowsError(try service.register(), file: file, line: line) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent, file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: plistURL), data, file: file, line: line)

        try service.unregister()
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: plistURL), data, file: file, line: line)
    }

    func testRegisterCreatesOwnedPlistAtomicallyWith0600PermissionsAndUnregisterRemovesIt() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemValid")
        let launchAgentsDir = tempDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        let (service, plistURL, executableURL) = makeService(in: launchAgentsDir)

        XCTAssertEqual(service.status, .disabled)

        try service.register()
        XCTAssertEqual(service.status, .enabled)

        let fileStat = try lstatItem(at: plistURL)
        XCTAssertEqual(fileStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(fileStat.st_uid, getuid())
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

        XCTAssertEqual(try posixPermissions(at: launchAgentsDir), 0o700)
        let entries = try FileManager.default.contentsOfDirectory(atPath: launchAgentsDir.path)
        XCTAssertEqual(entries, [plistURL.lastPathComponent])

        let writtenData = try Data(contentsOf: plistURL)
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: writtenData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(Set(parsed.keys), ["Label", "ProgramArguments", "RunAtLoad", "LimitLoadToSessionType"])
        XCTAssertEqual(parsed["Label"] as? String, bundleIdentifier)
        XCTAssertEqual(parsed["ProgramArguments"] as? [String], [executableURL.path])
        XCTAssertEqual(parsed["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(parsed["LimitLoadToSessionType"] as? String, "Aqua")

        try service.register()
        XCTAssertEqual(service.status, .enabled)
        XCTAssertEqual(try posixPermissions(at: plistURL), 0o600)

        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
    }

    func testForeignPlistsArePreserved() throws {
        let cases: [Data] = [
            try launchAgentPlist(["ProgramArguments": ["/usr/bin/env", "sh"]]),
            try launchAgentPlist(["ProgramArguments": ["/Applications/Kontext-Other.app/Contents/MacOS/Kontext"]]),
            try launchAgentPlist(["ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext", "--extra-arg"]]),
            try launchAgentPlist(["KeepAlive": true]),
            try launchAgentPlist(omitting: "LimitLoadToSessionType"),
            try launchAgentPlist(["LimitLoadToSessionType": "Background"]),
            try launchAgentPlist(["RunAtLoad": 1]),
            Data("not a valid plist".utf8)
        ]
        for data in cases {
            try assertForeignPlistPreserved(data: data)
        }
    }

    func testSymlinkToValidPlistIsRejectedAndTargetUntouched() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemSymlink")
        let (service, plistURL, _) = makeService(in: tempDir)

        let targetURL = tempDir.appendingPathComponent("real-target.plist", isDirectory: false)
        let targetData = try launchAgentPlist()
        try targetData.write(to: targetURL, options: .atomic)
        try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: targetURL)

        XCTAssertEqual(service.status, .disabled)

        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)

        try service.unregister()
        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
    }

    func testDanglingSymlinkIsRejectedAndPreserved() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemDangling")
        let (service, plistURL, _) = makeService(in: tempDir)

        let missingTarget = tempDir.appendingPathComponent("does-not-exist.plist", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: missingTarget)

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }

        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFLNK)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        try service.unregister()
        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFLNK)
    }

    func testDirectoryAtPlistPathIsRejectedAndPreserved() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemDir")
        let (service, plistURL, _) = makeService(in: tempDir)

        try FileManager.default.createDirectory(at: plistURL, withIntermediateDirectories: true)
        let sentinelURL = plistURL.appendingPathComponent("keep.txt", isDirectory: false)
        let sentinelData = Data("do not delete".utf8)
        try sentinelData.write(to: sentinelURL, options: .atomic)

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        try service.unregister()

        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(try Data(contentsOf: sentinelURL), sentinelData)
    }

    func testNamedPipeAtPlistPathIsRejectedWithoutBlockingAndPreserved() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemFIFO")
        let (service, plistURL, _) = makeService(in: tempDir)

        XCTAssertEqual(mkfifo(plistURL.path, 0o600), 0)

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        try service.unregister()

        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFIFO)
    }

    func testMainAppLoginItemServicePreservesForeignFallbackWhenUnregisteringSystemService() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppLoginItem")
        let (fallback, plistURL, _) = makeService(in: tempDir)
        let foreignData = try launchAgentPlist(["ProgramArguments": ["/bin/echo", "foreign"]])
        try foreignData.write(to: plistURL, options: .atomic)

        let systemService = StubSystemLoginItemService(status: .enabled)
        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)

        try mainService.unregister()

        XCTAssertEqual(systemService.unregisterCount, 1)
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)
    }

    func testMainAppLoginItemServiceMapsSystemStatusAndFallbackCorrectly() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppStatus")
        let (fallback, _, _) = makeService(in: tempDir)

        let casesWithoutFallback: [(SMAppService.Status, LoginItemController.Status)] = [
            (.notRegistered, .disabled),
            (.enabled, .enabled),
            (.requiresApproval, .requiresApproval),
            (.notFound, .unavailable)
        ]
        for (systemStatus, expected) in casesWithoutFallback {
            let mainService = MainAppLoginItemService(
                service: StubSystemLoginItemService(status: systemStatus),
                fallback: nil
            )
            XCTAssertEqual(mainService.status, expected)
        }

        let casesWithDisabledFallback: [(SMAppService.Status, LoginItemController.Status)] = [
            (.notRegistered, .disabled),
            (.enabled, .enabled),
            (.requiresApproval, .requiresApproval),
            (.notFound, .disabled)
        ]
        for (systemStatus, expected) in casesWithDisabledFallback {
            let mainService = MainAppLoginItemService(
                service: StubSystemLoginItemService(status: systemStatus),
                fallback: fallback
            )
            XCTAssertEqual(mainService.status, expected)
        }

        try fallback.register()
        XCTAssertEqual(
            MainAppLoginItemService(
                service: StubSystemLoginItemService(status: .notRegistered),
                fallback: fallback
            ).status,
            .enabled
        )
        XCTAssertEqual(
            MainAppLoginItemService(
                service: StubSystemLoginItemService(status: .notFound),
                fallback: fallback
            ).status,
            .enabled
        )
    }

    func testMainAppLoginItemServiceRegisterUsesFallbackWhenNotFoundAndThrowsWithoutOne() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppRegister")
        let (fallback, _, _) = makeService(in: tempDir)

        let noFallbackService = MainAppLoginItemService(
            service: StubSystemLoginItemService(status: .notFound),
            fallback: nil
        )
        XCTAssertThrowsError(try noFallbackService.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .applicationMustBeInstalled)
        }

        let notFoundSystem = StubSystemLoginItemService(status: .notFound)
        let withFallbackService = MainAppLoginItemService(service: notFoundSystem, fallback: fallback)
        try withFallbackService.register()
        XCTAssertEqual(fallback.status, .enabled)
        XCTAssertEqual(notFoundSystem.registerCount, 0)

        let notRegisteredSystem = StubSystemLoginItemService(status: .notRegistered)
        let directService = MainAppLoginItemService(service: notRegisteredSystem, fallback: nil)
        try directService.register()
        XCTAssertEqual(notRegisteredSystem.registerCount, 1)
        XCTAssertEqual(directService.status, .enabled)
    }

    func testMainAppLoginItemServiceRegisterRemovesOwnedFallbackAndPreservesForeignFallback() throws {
        let ownedDir = try makeTempDirectory(prefix: "KontextMainAppRegisterOwnedFallback")
        let (ownedFallback, ownedPlistURL, _) = makeService(in: ownedDir)
        try ownedFallback.register()
        XCTAssertEqual(ownedFallback.status, .enabled)

        let systemService = StubSystemLoginItemService(status: .notRegistered)
        let mainService = MainAppLoginItemService(service: systemService, fallback: ownedFallback)
        try mainService.register()

        XCTAssertEqual(systemService.registerCount, 1)
        XCTAssertEqual(ownedFallback.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedPlistURL.path))

        let foreignDir = try makeTempDirectory(prefix: "KontextMainAppRegisterForeignFallback")
        let (foreignFallback, foreignPlistURL, _) = makeService(in: foreignDir)
        let foreignData = try launchAgentPlist(["ProgramArguments": ["/bin/echo", "foreign"]])
        try foreignData.write(to: foreignPlistURL, options: .atomic)

        let systemServiceForForeign = StubSystemLoginItemService(status: .notRegistered)
        let mainServiceWithForeign = MainAppLoginItemService(
            service: systemServiceForForeign,
            fallback: foreignFallback
        )
        try mainServiceWithForeign.register()

        XCTAssertEqual(systemServiceForForeign.registerCount, 1)
        XCTAssertEqual(try Data(contentsOf: foreignPlistURL), foreignData)
    }

    func testMainAppLoginItemServiceRegisterFailurePreservesOwnedFallback() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppRegisterFail")
        let (fallback, plistURL, _) = makeService(in: tempDir)
        try fallback.register()
        XCTAssertEqual(fallback.status, .enabled)

        let failingSystem = StubSystemLoginItemService(status: .notRegistered)
        failingSystem.registerError = NSError(domain: "KontextTests", code: 42)
        let mainService = MainAppLoginItemService(service: failingSystem, fallback: fallback)

        XCTAssertThrowsError(try mainService.register())
        XCTAssertEqual(fallback.status, .enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testMainAppLoginItemServiceStatusReconcilesStaleOwnedFallbackOnlyWhenSystemEnabled() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppStatusReconcile")
        let (fallback, plistURL, _) = makeService(in: tempDir)
        try fallback.register()
        XCTAssertEqual(fallback.status, .enabled)

        let notRegisteredService = MainAppLoginItemService(
            service: StubSystemLoginItemService(status: .notRegistered),
            fallback: fallback
        )
        XCTAssertEqual(notRegisteredService.status, .enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))

        let requiresApprovalService = MainAppLoginItemService(
            service: StubSystemLoginItemService(status: .requiresApproval),
            fallback: fallback
        )
        XCTAssertEqual(requiresApprovalService.status, .requiresApproval)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))

        let enabledService = MainAppLoginItemService(
            service: StubSystemLoginItemService(status: .enabled),
            fallback: fallback
        )
        XCTAssertEqual(enabledService.status, .enabled)
        XCTAssertEqual(fallback.status, .enabled, "Reading status must not mutate the fallback")
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
        try enabledService.unregister()
        XCTAssertEqual(fallback.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        let foreignDir = try makeTempDirectory(prefix: "KontextMainAppStatusForeign")
        let (foreignFallback, foreignPlistURL, _) = makeService(in: foreignDir)
        let foreignData = try launchAgentPlist(["KeepAlive": true])
        try foreignData.write(to: foreignPlistURL, options: .atomic)

        let enabledWithForeign = MainAppLoginItemService(
            service: StubSystemLoginItemService(status: .enabled),
            fallback: foreignFallback
        )
        XCTAssertEqual(enabledWithForeign.status, .enabled)
        XCTAssertEqual(try Data(contentsOf: foreignPlistURL), foreignData)
    }
    func testMainAppLoginItemServiceUnregisterStillDisablesSystemWhenFallbackRemovalFails() throws {
        try XCTSkipIf(geteuid() == 0)
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppUnregisterFallbackError")
        let launchAgentsDir = tempDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        let (fallback, plistURL, _) = makeService(in: launchAgentsDir)
        try fallback.register()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: launchAgentsDir.path
        )
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: launchAgentsDir.path
            )
        }

        let systemService = StubSystemLoginItemService(status: .enabled)
        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)

        XCTAssertThrowsError(try mainService.unregister())
        XCTAssertEqual(systemService.unregisterCount, 1)
        XCTAssertEqual(systemService.status, .notRegistered)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testExclusivePublishDoesNotOverwriteExistingPlist() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLaunchAgentPublish")
        let source = tempDir.appendingPathComponent("temp.plist")
        let existing = tempDir.appendingPathComponent("existing.plist")
        let target = tempDir.appendingPathComponent("target.plist")
        try Data("new".utf8).write(to: source)
        try Data("foreign".utf8).write(to: existing)

        XCTAssertEqual(
            LaunchAgentLoginItemService.publishExclusively(from: source, to: existing),
            .alreadyExists
        )
        XCTAssertEqual(try Data(contentsOf: existing), Data("foreign".utf8))
        XCTAssertEqual(
            LaunchAgentLoginItemService.publishExclusively(from: source, to: target),
            .published
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
    }

    func testRegisterCreatesIntermediateParentsWithDefaultPermissionsAndLeafWith0700() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemParents")
        let referenceDir = tempDir.appendingPathComponent("Reference", isDirectory: true)
        try FileManager.default.createDirectory(at: referenceDir, withIntermediateDirectories: true)
        let defaultPermissions = try posixPermissions(at: referenceDir)

        let intermediateDir = tempDir.appendingPathComponent("Home", isDirectory: true)
        let libraryDir = intermediateDir.appendingPathComponent("Library", isDirectory: true)
        let launchAgentsDir = libraryDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        let (service, plistURL, _) = makeService(in: launchAgentsDir)

        try service.register()

        XCTAssertEqual(try posixPermissions(at: intermediateDir), defaultPermissions)
        XCTAssertEqual(try posixPermissions(at: libraryDir), defaultPermissions)
        XCTAssertEqual(try posixPermissions(at: launchAgentsDir), 0o700)
        XCTAssertEqual(try posixPermissions(at: plistURL), 0o600)
    }

    func testRegisterTightensExistingLeafDirectoryTo0700WithoutChangingParent() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemTightenLeaf")
        let libraryDir = tempDir.appendingPathComponent("Library", isDirectory: true)
        let launchAgentsDir = libraryDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(
            at: launchAgentsDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: libraryDir.path
        )
        let (service, plistURL, _) = makeService(in: launchAgentsDir)

        try service.register()

        XCTAssertEqual(try posixPermissions(at: libraryDir), 0o755)
        XCTAssertEqual(try posixPermissions(at: launchAgentsDir), 0o700)
        XCTAssertEqual(try posixPermissions(at: plistURL), 0o600)
    }

    func testRegisterPublishesThroughPinnedDirectoryDescriptorWhenPathIsSwapped() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemPinnedPublish")
        let launchAgentsDir = tempDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        let originalMovedDir = tempDir.appendingPathComponent("LaunchAgents-original", isDirectory: true)
        let executableURL = URL(fileURLWithPath: "/Applications/Kontext.app/Contents/MacOS/Kontext")
        let plistName = "\(bundleIdentifier).plist"
        let plistURL = launchAgentsDir.appendingPathComponent(plistName, isDirectory: false)

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier,
            beforePublish: {
                try FileManager.default.moveItem(at: launchAgentsDir, to: originalMovedDir)
                try FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: false)
            }
        )

        try service.register()

        let decoyEntries = try FileManager.default.contentsOfDirectory(atPath: launchAgentsDir.path)
        XCTAssertTrue(decoyEntries.isEmpty, "Swapped decoy directory must not receive the plist")

        let originalEntries = try FileManager.default.contentsOfDirectory(atPath: originalMovedDir.path)
        XCTAssertEqual(originalEntries, [plistName])
        let publishedURL = originalMovedDir.appendingPathComponent(plistName, isDirectory: false)
        XCTAssertEqual(try posixPermissions(at: publishedURL), 0o600)
    }

    func testExclusivePublishInDescriptorRetriesEINTRAndFallsBackToLinkatOnENOTSUP() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLaunchAgentPublishAt")
        let sourceName = "temp.plist"
        let targetName = "target.plist"
        let existingName = "existing.plist"
        let sourceURL = tempDir.appendingPathComponent(sourceName)
        let targetURL = tempDir.appendingPathComponent(targetName)
        let existingURL = tempDir.appendingPathComponent(existingName)
        try Data("new".utf8).write(to: sourceURL)
        try Data("foreign".utf8).write(to: existingURL)

        let directoryDescriptor = open(tempDir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(directoryDescriptor, 0)
        defer {
            close(directoryDescriptor)
        }

        var renameAttempts = 0
        var linkAttempts = 0
        let result = LaunchAgentLoginItemService.publishExclusively(
            in: directoryDescriptor,
            from: sourceName,
            to: targetName,
            renameExclusive: { fromDir, _, toDir, _, flags in
                XCTAssertEqual(fromDir, directoryDescriptor)
                XCTAssertEqual(toDir, directoryDescriptor)
                XCTAssertEqual(flags, UInt32(RENAME_EXCL))
                renameAttempts += 1
                return renameAttempts == 1 ? EINTR : ENOTSUP
            },
            linkExclusive: { fromDir, fromName, toDir, toName, flags in
                XCTAssertEqual(fromDir, directoryDescriptor)
                XCTAssertEqual(toDir, directoryDescriptor)
                XCTAssertEqual(flags, 0)
                linkAttempts += 1
                if linkAttempts == 1 {
                    return EINTR
                }
                return linkat(fromDir, fromName, toDir, toName, flags) == 0 ? 0 : errno
            }
        )
        XCTAssertEqual(result, .published)
        XCTAssertEqual(renameAttempts, 2)
        XCTAssertEqual(linkAttempts, 2)
        XCTAssertEqual(try Data(contentsOf: targetURL), Data("new".utf8))

        let existingResult = LaunchAgentLoginItemService.publishExclusively(
            in: directoryDescriptor,
            from: sourceName,
            to: existingName,
            renameExclusive: { _, _, _, _, _ in ENOTSUP }
        )
        XCTAssertEqual(existingResult, .alreadyExists)
        XCTAssertEqual(try Data(contentsOf: existingURL), Data("foreign".utf8))

        let failedResult = LaunchAgentLoginItemService.publishExclusively(
            in: directoryDescriptor,
            from: sourceName,
            to: "other.plist",
            renameExclusive: { _, _, _, _, _ in ENOTSUP },
            linkExclusive: { _, _, _, _, _ in EIO }
        )
        XCTAssertEqual(failedResult, .failed(EIO))
    }

    func testUnregisterPreservesForeignPlistSwappedAfterInspection() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemUnregisterSwapForeign")
        let executableURL = URL(fileURLWithPath: "/Applications/Kontext.app/Contents/MacOS/Kontext")
        let plistURL = tempDir.appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        let foreignData = try launchAgentPlist(["ProgramArguments": ["/bin/echo", "foreign"]])

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier,
            beforeUnlinkVerification: {
                let replacementURL = tempDir.appendingPathComponent("foreign-swap.plist", isDirectory: false)
                try foreignData.write(to: replacementURL, options: .atomic)
                _ = try FileManager.default.replaceItemAt(plistURL, withItemAt: replacementURL)
            }
        )

        try service.register()
        XCTAssertEqual(service.status, .enabled)

        try service.unregister()

        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)
    }

    func testUnregisterPreservesSymlinkSwappedAfterInspection() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemUnregisterSwapSymlink")
        let executableURL = URL(fileURLWithPath: "/Applications/Kontext.app/Contents/MacOS/Kontext")
        let plistURL = tempDir.appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        let targetURL = tempDir.appendingPathComponent("real-target.plist", isDirectory: false)
        let targetData = try launchAgentPlist()
        try targetData.write(to: targetURL, options: .atomic)

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier,
            beforeUnlinkVerification: {
                try FileManager.default.removeItem(at: plistURL)
                try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: targetURL)
            }
        )

        try service.register()
        XCTAssertEqual(service.status, .enabled)

        try service.unregister()

        XCTAssertEqual(try lstatItem(at: plistURL).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
    }

    func testMainAppLoginItemServiceRecognizesSystemAndUserApplicationsFolders() {
        let homeURL = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        let accepted = [
            URL(fileURLWithPath: "/Applications/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/Applications/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/Applications/Tools/Kontext.app", isDirectory: true)
        ]
        for url in accepted {
            XCTAssertTrue(
                MainAppLoginItemService.isInstalledInApplicationsFolder(
                    bundleURL: url,
                    homeDirectoryURL: homeURL
                ),
                url.path
            )
        }

        let rejected = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/ApplicationsExtra/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/ApplicationsExtra/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/Applications/../Desktop/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Volumes/Kontext/Kontext.app", isDirectory: true),
            URL(fileURLWithPath: "/Users/example/Downloads/Kontext.app", isDirectory: true)
        ]
        for url in rejected {
            XCTAssertFalse(
                MainAppLoginItemService.isInstalledInApplicationsFolder(
                    bundleURL: url,
                    homeDirectoryURL: homeURL
                ),
                url.path
            )
        }
    }

    func testMainAppLoginItemServiceSupportsFallbackLaunchAgentInUserApplications() throws {
        let tempHome = try makeTempDirectory(prefix: "KontextUserAppsHome")
        let userAppURL = tempHome
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Kontext.app", isDirectory: true)
        let executableURL = userAppURL.appendingPathComponent("Contents/MacOS/Kontext", isDirectory: false)
        let stubSystem = StubSystemLoginItemService(status: .notFound)

        let service = MainAppLoginItemService(
            service: stubSystem,
            bundleURL: userAppURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier,
            homeDirectoryURL: tempHome
        )

        XCTAssertEqual(service.status, .disabled)
        try service.register()
        XCTAssertEqual(service.status, .enabled)
        XCTAssertEqual(stubSystem.registerCount, 0)

        let plistURL = tempHome
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        XCTAssertEqual(try posixPermissions(at: plistURL), 0o600)
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: try Data(contentsOf: plistURL),
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(parsed["ProgramArguments"] as? [String], [executableURL.path])

        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        let desktopService = MainAppLoginItemService(
            service: stubSystem,
            bundleURL: tempHome.appendingPathComponent("Desktop/Kontext.app", isDirectory: true),
            executableURL: tempHome.appendingPathComponent("Desktop/Kontext.app/Contents/MacOS/Kontext", isDirectory: false),
            bundleIdentifier: bundleIdentifier,
            homeDirectoryURL: tempHome
        )
        XCTAssertEqual(desktopService.status, .unavailable)
        XCTAssertThrowsError(try desktopService.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .applicationMustBeInstalled)
        }
    }
}

@MainActor
private final class StubSystemLoginItemService: SystemLoginItemServicing {
    var status: SMAppService.Status
    var registerError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        status = .notRegistered
    }
}
