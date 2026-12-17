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
}
