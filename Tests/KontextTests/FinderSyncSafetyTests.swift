import Foundation
import XCTest

final class FinderSyncSafetyTests: XCTestCase {
    func testFinderSyncExtensionAvoidsMainActorIsolationAssertions() throws {
        let code = try finderSyncCode()

        XCTAssertFalse(
            code.contains("@MainActor"),
            "FIFinderSync is instantiated on an XPC queue; @MainActor triggers SIGTRAP in Swift 6"
        )
        XCTAssertFalse(
            code.contains("MainActor.assumeIsolated"),
            "FIFinderSync callbacks may execute off the main queue; MainActor.assumeIsolated triggers SIGTRAP"
        )
    }

    func testFinderSyncNeverDispatchesIPCURLWithoutExplicitHostApplication() throws {
        let code = try finderSyncCode()

        XCTAssertTrue(
            code.contains("EnclosingHost.hostAppURL("),
            "FinderSync must validate the enclosing host bundle structure and identifier via EnclosingHost before IPC dispatch"
        )
        let openCalls = code.matches(of: /\.open\(/)
        XCTAssertFalse(openCalls.isEmpty, "FinderSync must dispatch IPC URLs to the host")
        for call in openCalls {
            XCTAssertNotNil(
                code[call.range.upperBound...].prefixMatch(of: /\s*\[[^\]]*\]\s*,\s*withApplicationAt:/),
                "IPC URLs carrying ipc.token must target the enclosing host app explicitly; untargeted open(url) leaks the token to arbitrary kontext:// handlers"
            )
        }
    }

    func testFinderSyncUsesXPCSafeTagsWithoutRepresentedObjectOrSharedMenuState() throws {
        let code = try finderSyncCode()

        XCTAssertFalse(
            code.contains("representedObject"),
            "FinderSync menu items must only use XPC-safe fields, never representedObject"
        )
        XCTAssertFalse(
            code.contains("lastMenuKind"),
            "FinderSync must bind menu actions to originating snapshots instead of shared lastMenuKind"
        )
        XCTAssertFalse(
            code.contains("lastTemplatesSnapshot"),
            "FinderSync must bind template actions to originating snapshots instead of shared lastTemplatesSnapshot"
        )
        XCTAssertTrue(
            code.contains(/case\s+\.contextualMenuForSidebar:\s*return\s+nil/),
            "FinderSync must keep sidebar menus returning nil"
        )
        XCTAssertTrue(
            code.contains(".registerMenu(") && code.contains(".resolve("),
            "FinderSync must register and resolve menu action contexts via FinderMenuContextStore"
        )
    }

    func testFinderSyncNeverUsesHostDataDirectoryOverride() throws {
        let code = try finderSyncCode()

        XCTAssertFalse(
            code.contains("hostSupportDirectoryURL"),
            "Sandboxed FinderSync must stay anchored to the real user home via KontextConstants.supportDirectoryURL()"
        )
        XCTAssertFalse(
            code.contains("KONTEXT_DATA_DIR"),
            "Sandboxed FinderSync must not honor KONTEXT_DATA_DIR"
        )
        XCTAssertFalse(
            code.contains("dataDirectoryEnvironmentKey"),
            "Sandboxed FinderSync must not honor KONTEXT_DATA_DIR"
        )
    }

    private func finderSyncCode() throws -> String {
        let sourceURL = repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        return try String(contentsOf: sourceURL, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }
}
