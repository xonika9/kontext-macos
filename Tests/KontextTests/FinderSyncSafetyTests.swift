import Foundation
import XCTest

final class FinderSyncSafetyTests: XCTestCase {
    func testFinderSyncExtensionAvoidsMainActorIsolationAssertions() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let finderSyncURL = repoRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        let source = try String(contentsOf: finderSyncURL, encoding: .utf8)

        let codeLines = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        XCTAssertFalse(
            codeLines.contains("@MainActor"),
            "FIFinderSync is instantiated on an XPC queue; @MainActor triggers SIGTRAP in Swift 6"
        )
        XCTAssertFalse(
            codeLines.contains("MainActor.assumeIsolated"),
            "FIFinderSync callbacks may execute off the main queue; MainActor.assumeIsolated triggers SIGTRAP"
        )
    }

    func testFinderSyncNeverDispatchesIPCURLWithoutExplicitHostApplication() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let finderSyncURL = repoRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        let source = try String(contentsOf: finderSyncURL, encoding: .utf8)

        let codeLines = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        XCTAssertTrue(
            codeLines.contains("EnclosingHost.hostAppURL("),
            "FinderSync must validate the enclosing host bundle structure and identifier via EnclosingHost before IPC dispatch"
        )
        XCTAssertTrue(
            codeLines.contains("withApplicationAt: hostAppURL"),
            "IPC URLs carrying ipc.token must target the enclosing host app bundle explicitly"
        )
        XCTAssertFalse(
            codeLines.contains("NSWorkspace.shared.open(url"),
            "Untargeted NSWorkspace.shared.open(url) leaks ipc.token to arbitrary kontext:// scheme handlers"
        )
    }
}
