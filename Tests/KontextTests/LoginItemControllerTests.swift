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

    private func encodePlist(_ dictionary: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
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

        var fileStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(fileStat.st_uid, getuid())
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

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

        // Re-registering an owned plist succeeds and keeps 0600 permissions.
        try service.register()
        XCTAssertEqual(service.status, .enabled)
        XCTAssertEqual(lstat(plistURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        // Unregistering again when missing is a no-op.
        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
    }

    func testForeignPlistWithAlteredCommandIsPreserved() throws {
        let data = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/usr/bin/env", "sh"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try assertForeignPlistPreserved(data: data)
    }

    func testForeignPlistWithRelocatedExecutablePathIsPreserved() throws {
        let data = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext-Other.app/Contents/MacOS/Kontext"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try assertForeignPlistPreserved(data: data)
    }

    func testForeignPlistWithAlteredArgumentsIsPreserved() throws {
        let data = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext", "--extra-arg"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try assertForeignPlistPreserved(data: data)
    }

    func testForeignPlistWithUnexpectedExtraKeysIsPreserved() throws {
        let data = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "KeepAlive": true
        ])
        try assertForeignPlistPreserved(data: data)
    }

    func testForeignPlistWithMissingExpectedKeyOrWrongValuesIsPreserved() throws {
        let missingSessionType = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext"],
            "RunAtLoad": true
        ])
        try assertForeignPlistPreserved(data: missingSessionType)

        let wrongSessionType = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Background"
        ])
        try assertForeignPlistPreserved(data: wrongSessionType)

        let numericRunAtLoad = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Kontext.app/Contents/MacOS/Kontext"],
            "RunAtLoad": 1,
            "LimitLoadToSessionType": "Aqua"
        ])
        try assertForeignPlistPreserved(data: numericRunAtLoad)

        let corruptData = Data("not a valid plist".utf8)
        try assertForeignPlistPreserved(data: corruptData)
    }

    func testSymlinkToValidPlistIsRejectedAndTargetUntouched() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextLoginItemSymlink")
        let (service, plistURL, executableURL) = makeService(in: tempDir)

        let targetURL = tempDir.appendingPathComponent("real-target.plist", isDirectory: false)
        let targetData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try targetData.write(to: targetURL, options: .atomic)
        try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: targetURL)

        XCTAssertEqual(service.status, .disabled)

        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        var linkStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)

        try service.unregister()
        XCTAssertEqual(lstat(plistURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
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

        var linkStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        try service.unregister()
        XCTAssertEqual(lstat(plistURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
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

        var dirStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & S_IFMT, S_IFDIR)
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

        var fifoStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &fifoStat), 0)
        XCTAssertEqual(fifoStat.st_mode & S_IFMT, S_IFIFO)
    }

    func testMainAppLoginItemServicePreservesForeignFallbackWhenUnregisteringSystemService() throws {
        let tempDir = try makeTempDirectory(prefix: "KontextMainAppLoginItem")
        let (fallback, plistURL, _) = makeService(in: tempDir)
        let foreignData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/bin/echo", "foreign"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try foreignData.write(to: plistURL, options: .atomic)

        let systemService = StubSystemLoginItemService(status: .enabled)
        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)

        try mainService.unregister()

        XCTAssertEqual(systemService.unregisterCount, 1)
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)
    }
}

@MainActor
private final class StubSystemLoginItemService: SystemLoginItemServicing {
    var status: SMAppService.Status
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        status = .notRegistered
    }
}
