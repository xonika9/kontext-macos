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

    func testFinderSyncCopiesCachedVSCodeIconOnlyUnderStateLock() throws {
        let code = try finderSyncCode()
        guard let methodBody = extractFunctionBody(named: "vsCodeMenuImage", from: code) else {
            return XCTFail("Expected vsCodeMenuImage(for:) in FinderSync.swift")
        }

        let lockBlocks = extractStateLockBlocks(from: methodBody)
        XCTAssertEqual(
            lockBlocks.count,
            2,
            "vsCodeMenuImage(for:) must synchronize both the cache-hit and cache-store paths with stateLock"
        )
        XCTAssertTrue(
            lockBlocks.allSatisfy { $0.contains(".copy()") },
            "NSImage.copy() on cachedVSCodeIcon must run while holding stateLock on both cache-hit and cache-store paths"
        )

        var outsideLocks = methodBody
        for block in lockBlocks {
            outsideLocks = outsideLocks.replacingOccurrences(of: block, with: "")
        }
        XCTAssertFalse(
            outsideLocks.contains("cachedVSCodeIcon"),
            "cachedVSCodeIcon must not be accessed outside stateLock.withLock"
        )
        XCTAssertFalse(
            outsideLocks.contains("resized.copy()"),
            "Stored resized icon must be copied inside stateLock.withLock before releasing the lock"
        )
        XCTAssertFalse(
            outsideLocks.contains("cached.copy()"),
            "Cached icon must be copied inside stateLock.withLock before releasing the lock"
        )
    }

    func testFinderSyncReusesStoredIPCTokenStoreAndVSCodeDiscoveryCache() throws {
        let code = try finderSyncCode()

        let tokenStoreInstantiations = code.matches(of: /IPCTokenStore\(\)/)
        XCTAssertEqual(
            tokenStoreInstantiations.count,
            1,
            "FinderSync must reuse a single stored IPCTokenStore instance instead of allocating one per action click"
        )
        XCTAssertTrue(
            code.contains(/private\s+let\s+\w+\s*=\s*IPCTokenStore\(\)/),
            "IPCTokenStore must be stored as a property on KontextFinderSync"
        )
        XCTAssertFalse(
            code.contains("IPCTokenStore().readToken()"),
            "Action handlers must read tokens from the stored tokenStore property"
        )

        XCTAssertTrue(
            code.contains(/private\s+let\s+\w+\s*=\s*VSCodeDiscoveryCache\(\)/),
            "FinderSync must reuse a stored VSCodeDiscoveryCache instance"
        )
        XCTAssertFalse(
            code.contains("VSCodeDiscovery().locateApplication()"),
            "FinderSync menu(for:) must use the cached VSCodeDiscoveryCache instead of uncached per-click discovery"
        )
        if let invalidateBody = extractFunctionBody(named: "invalidateCachedState", from: code) {
            XCTAssertTrue(
                invalidateBody.contains("vsCodeDiscoveryCache.invalidate()"),
                "invalidateCachedState() must invalidate vsCodeDiscoveryCache"
            )
        } else {
            XCTFail("Expected invalidateCachedState() in FinderSync.swift")
        }
    }

    private func extractFunctionBody(named name: String, from code: String) -> String? {
        guard let nameRange = code.range(of: "func \(name)("),
              let openBrace = code[nameRange.upperBound...].firstIndex(of: "{") else {
            return nil
        }
        var depth = 0
        var index = openBrace
        while index < code.endIndex {
            let char = code[index]
            if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    return String(code[openBrace...index])
                }
            }
            index = code.index(after: index)
        }
        return nil
    }

    private func extractStateLockBlocks(from code: String) -> [String] {
        var blocks: [String] = []
        var searchStart = code.startIndex
        while let matchRange = code.range(of: "stateLock.withLock", range: searchStart..<code.endIndex),
              let openBrace = code[matchRange.upperBound...].firstIndex(of: "{") {
            var depth = 0
            var index = openBrace
            while index < code.endIndex {
                let char = code[index]
                if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 {
                        blocks.append(String(code[matchRange.lowerBound...index]))
                        searchStart = code.index(after: index)
                        break
                    }
                }
                index = code.index(after: index)
            }
            if depth != 0 {
                break
            }
        }
        return blocks
    }

    private func finderSyncCode() throws -> String {
        let sourceURL = repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        return try String(contentsOf: sourceURL, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }
}
