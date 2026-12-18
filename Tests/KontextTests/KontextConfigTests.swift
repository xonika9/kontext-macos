import Foundation
import XCTest
@testable import KontextCore

final class KontextConfigTests: XCTestCase {
    func testDefaultConfigHasExpectedCanonicalOrderAndEnabledFlags() {
        let config = KontextConfig.default

        XCTAssertEqual(config.schemaVersion, 1)
        XCTAssertEqual(config.actions.map(\.id), [.copyPath, .openInVSCode, .createFile])
        XCTAssertEqual(config.actions.map(\.isEnabled), [true, true, false])
    }

    func testActionRegistryDescriptorsMatchV1Contract() {
        XCTAssertEqual(KontextAction.defaultDescriptors.map(\.id), [.copyPath, .openInVSCode, .createFile])
        XCTAssertEqual(KontextAction.descriptor(for: .copyPath)?.defaultEnabled, true)
        XCTAssertEqual(KontextAction.descriptor(for: .openInVSCode)?.defaultEnabled, true)
        XCTAssertEqual(KontextAction.descriptor(for: .createFile)?.defaultEnabled, false)
        XCTAssertFalse(KontextAction.descriptor(for: .copyPath)?.supportedContexts.contains(.sidebar) ?? true)
    }

    func testAtomicSaveAndLoadPreservesOrderAndToggles() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("nested/Support/config.json", isDirectory: false)
        let store = KontextConfigStore(fileURL: fileURL)

        var config = KontextConfig.default
        config.actions = [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true)
        ]

        try store.save(config)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let directoryEntries = try FileManager.default.contentsOfDirectory(atPath: fileURL.deletingLastPathComponent().path)
        XCTAssertEqual(directoryEntries, ["config.json"])

        XCTAssertEqual(try store.load(), config)
        XCTAssertEqual(store.loadCached(), config)

        let freshStore = KontextConfigStore(fileURL: fileURL)
        let loaded = freshStore.loadCached()
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(loaded.actions.map(\.id), [.createFile, .copyPath, .openInVSCode])
        XCTAssertEqual(loaded.actions.map(\.isEnabled), [true, false, true])
    }

    func testDecodeIgnoresUnknownActionIDsAndAppendsMissingKnownActions() throws {
        let json = """
        {
          "schemaVersion": 1,
          "actions": [
            { "id": "futureAction", "isEnabled": true },
            { "id": "openInVSCode", "isEnabled": false },
            { "id": "copyPath", "isEnabled": false },
            { "id": {}, "isEnabled": true }
          ]
        }
        """
        let config = try JSONDecoder().decode(KontextConfig.self, from: Data(json.utf8))

        XCTAssertEqual(config.actions.map(\.id), [.openInVSCode, .copyPath, .createFile])
        XCTAssertEqual(config.actions.map(\.isEnabled), [false, false, false])
    }

    func testDecodeDeduplicatesKnownActionsAndUsesDefaultEnabledWhenMissing() throws {
        let json = """
        {
          "schemaVersion": 1,
          "actions": [
            { "id": "copyPath" },
            { "id": "copyPath", "isEnabled": true },
            { "id": "createFile", "isEnabled": "yes" }
          ]
        }
        """
        let config = try JSONDecoder().decode(KontextConfig.self, from: Data(json.utf8))

        XCTAssertEqual(config.actions.map(\.id), [.copyPath, .createFile, .openInVSCode])
        XCTAssertEqual(config.actions.map(\.isEnabled), [true, false, true])
    }

    func testCorruptJSONRetainsCachedLastValidConfig() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        var custom = KontextConfig.default
        custom.actions = [
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ]
        try store.save(custom)
        XCTAssertEqual(store.loadCached(), custom)

        try Data("{ definitely not valid json".utf8).write(to: fileURL)

        let cached = store.loadCached()
        XCTAssertEqual(cached, custom)
        XCTAssertEqual(store.loadCached(), custom)
    }

    func testCorruptJSONFallsBackToDefaultsOnColdRead() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        try Data("not json at all".utf8).write(to: fileURL)

        let store = KontextConfigStore(fileURL: fileURL)
        XCTAssertEqual(store.loadCached(), .default)
    }

    func testMissingFileFallsBackToDefaults() throws {
        let directory = try makeTempDirectory()
        let store = KontextConfigStore(fileURL: directory.appendingPathComponent("missing/config.json"))

        XCTAssertEqual(store.loadCached(), .default)
    }

    func testCachePicksUpReplacementValidConfigAfterFailedRead() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let reader = KontextConfigStore(fileURL: fileURL)

        var first = KontextConfig.default
        first.actions[0].isEnabled = false
        try reader.save(first)
        XCTAssertEqual(reader.loadCached(), first)

        try Data("broken".utf8).write(to: fileURL)
        XCTAssertEqual(reader.loadCached(), first)

        var second = KontextConfig.default
        second.actions = [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true)
        ]
        let writer = KontextConfigStore(fileURL: fileURL)
        try writer.save(second)

        XCTAssertEqual(reader.loadCached(), second)
    }

    func testInvalidateCacheStampRetainsLastValidConfigThenPicksUpNewConfig() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        var first = KontextConfig.default
        first.actions = [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: true)
        ]
        try store.save(first)
        XCTAssertEqual(store.loadCached(), first)

        store.invalidateCacheStamp()
        try Data("{ temporarily corrupted".utf8).write(to: fileURL)
        XCTAssertEqual(store.loadCached(), first)

        var second = KontextConfig.default
        second.actions = [
            ActionEntry(id: .createFile, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true)
        ]
        let writer = KontextConfigStore(fileURL: fileURL)
        try writer.save(second)

        XCTAssertEqual(store.loadCached(), second)
    }

    func testSaveRefusesToOverwriteNewerSchemaVersionAndPreservesExactBytes() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let v2JSON = """
        {
          "schemaVersion": 2,
          "futureFeature": { "enabled": true, "mode": "beta" },
          "actions": [
            { "id": "openInVSCode", "isEnabled": true },
            { "id": "copyPath", "isEnabled": false }
          ]
        }
        """
        let v2Data = Data(v2JSON.utf8)
        try v2Data.write(to: fileURL)

        let store = KontextConfigStore(fileURL: fileURL)
        let loaded = store.loadCached()
        XCTAssertEqual(loaded.schemaVersion, 2)
        XCTAssertTrue(loaded.hasUnsupportedNewerSchemaVersion)

        XCTAssertThrowsError(try store.save(.default)) { error in
            XCTAssertEqual(
                error as? KontextConfigStoreError,
                .unsupportedNewerSchemaVersion(found: 2, supported: KontextConfig.currentSchemaVersion)
            )
        }

        XCTAssertEqual(try Data(contentsOf: fileURL), v2Data)
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(entries, ["config.json"])

        let v1Data = try JSONEncoder().encode(KontextConfig.default)
        try v1Data.write(to: fileURL)

        var updated = KontextConfig.default
        updated.actions[0].isEnabled = false
        try store.save(updated)
        XCTAssertEqual(try store.load(), updated)
    }

    func testSaveFailureDuringAtomicReplaceLeavesExistingFileAndCacheUnchanged() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let initialStore = KontextConfigStore(fileURL: fileURL)
        let initial = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: true)
        ])
        try initialStore.save(initial)
        let initialBytes = try Data(contentsOf: fileURL)

        let failingStore = KontextConfigStore(
            fileURL: fileURL,
            replaceFile: { _, _ in EIO }
        )
        XCTAssertEqual(failingStore.loadCached(), initial)

        var modified = initial
        modified.actions[0].isEnabled = false
        XCTAssertThrowsError(try failingStore.save(modified)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .atomicReplaceFailed(EIO))
        }

        XCTAssertEqual(try Data(contentsOf: fileURL), initialBytes)
        XCTAssertEqual(failingStore.loadCached(), initial)
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(entries, ["config.json"])
    }

    // MARK: - IPCTokenStore

    func testEnsureTokenCreatesValid0600TokenAndReusesIt() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        let store = IPCTokenStore(fileURL: tokenURL)

        XCTAssertNil(store.readToken())

        let token = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(token))
        XCTAssertEqual(token.utf8.count, 64)
        XCTAssertNotNil(token.range(of: "^[0-9a-f]{64}$", options: .regularExpression))

        let attributes = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
        XCTAssertEqual(permissions, 0o600)

        XCTAssertEqual(store.readToken(), token)
        XCTAssertEqual(try store.ensureToken(), token)

        let secondStore = IPCTokenStore(fileURL: tokenURL)
        XCTAssertEqual(secondStore.readToken(), token)
        XCTAssertEqual(try secondStore.ensureToken(), token)
    }

    func testEnsureTokenReplacesInvalidTokenFileAtomicallyWith0600Permissions() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        try FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-a-valid-token".utf8).write(to: tokenURL)

        let store = IPCTokenStore(fileURL: tokenURL)
        XCTAssertNil(store.readToken())

        let token = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(token))
        XCTAssertEqual(store.readToken(), token)

        let attributes = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
        XCTAssertEqual(permissions, 0o600)

        let entries = try FileManager.default.contentsOfDirectory(atPath: tokenURL.deletingLastPathComponent().path)
        XCTAssertEqual(entries, ["ipc.token"])
    }

    func testReadTokenRejectsWiderPermissionsAndEnsureTokenReplacesWith0600() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        try FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let exposedToken = IPCTokenStore.generateToken()
        try Data(exposedToken.utf8).write(to: tokenURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tokenURL.path)

        let store = IPCTokenStore(fileURL: tokenURL)
        XCTAssertNil(store.readToken(), "Token file with 0644 permissions must be rejected")

        let rotatedToken = try store.ensureToken()
        XCTAssertTrue(IPCTokenStore.isValidToken(rotatedToken))
        XCTAssertNotEqual(rotatedToken, exposedToken, "Insecure token must be rotated to a fresh secret")
        XCTAssertEqual(store.readToken(), rotatedToken)

        let attributes = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
        XCTAssertEqual(permissions, 0o600)
    }

    func testReadTokenRejectsSymlinkToValidToken() throws {
        let directory = try makeTempDirectory()
        let realTokenURL = directory.appendingPathComponent("real.token")
        let realStore = IPCTokenStore(fileURL: realTokenURL)
        _ = try realStore.ensureToken()

        let symlinkURL = directory.appendingPathComponent("ipc.token")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTokenURL)

        let symlinkStore = IPCTokenStore(fileURL: symlinkURL)
        XCTAssertNil(symlinkStore.readToken(), "Symlinked ipc.token must be rejected")
    }

    func testReadTokenDoesNotCreateFile() throws {
        let directory = try makeTempDirectory()
        let tokenURL = directory.appendingPathComponent("Support/ipc.token")
        let store = IPCTokenStore(fileURL: tokenURL)

        XCTAssertNil(store.readToken())
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenURL.deletingLastPathComponent().path))
    }

    func testGeneratedTokensAreUniqueHexStrings() {
        let first = IPCTokenStore.generateToken()
        let second = IPCTokenStore.generateToken()

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(IPCTokenStore.isValidToken(first))
        XCTAssertTrue(IPCTokenStore.isValidToken(second))
        XCTAssertFalse(IPCTokenStore.isValidToken(String(first.dropLast())))
        XCTAssertFalse(IPCTokenStore.isValidToken(String(repeating: "z", count: 64)))
        XCTAssertFalse(IPCTokenStore.isValidToken(""))
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(IPCTokenStore.constantTimeEquals("", ""))
        XCTAssertTrue(IPCTokenStore.constantTimeEquals("secret-token", "secret-token"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "secret-tokeN"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "secret-token-extra"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("secret-token", "short"))
        XCTAssertFalse(IPCTokenStore.constantTimeEquals("short", "secret-token"))
    }
}
