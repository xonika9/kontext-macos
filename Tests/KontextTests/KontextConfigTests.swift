import Darwin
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

    func testFIFOConfigWithoutWriterFailsPromptlyAndKeepsLastValidConfig() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        var custom = KontextConfig.default
        custom.actions = [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true)
        ]
        try store.save(custom)
        XCTAssertEqual(store.loadCached(), custom)

        try FileManager.default.removeItem(at: fileURL)
        XCTAssertEqual(mkfifo(fileURL.path, 0o600), 0, "mkfifo failed with errno \(errno)")

        let start = CFAbsoluteTimeGetCurrent()
        let cached = store.loadCached()
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertEqual(cached, custom)
        XCTAssertLessThan(elapsed, 1.0, "Reading a FIFO without a writer must not block")

        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .nonRegularFile)
        }
    }

    func testSymlinkConfigIsRejectedAndKeepsLastValidConfig() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let targetURL = directory.appendingPathComponent("external.json")
        let store = KontextConfigStore(fileURL: fileURL)

        var first = KontextConfig.default
        first.actions = [
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ]
        try store.save(first)
        XCTAssertEqual(store.loadCached(), first)

        var second = KontextConfig.default
        second.actions = [
            ActionEntry(id: .createFile, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true)
        ]
        let externalStore = KontextConfigStore(fileURL: targetURL)
        try externalStore.save(second)

        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: targetURL)

        XCTAssertEqual(store.loadCached(), first)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .openFailed(ELOOP))
        }
    }

    func testOversizedAndGrowingConfigIsRejectedAndKeepsLastValidConfig() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        var custom = KontextConfig.default
        custom.actions = [
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: true)
        ]
        try store.save(custom)
        XCTAssertEqual(store.loadCached(), custom)

        let baseJSON = Data("{\"schemaVersion\":1,\"actions\":[]}".utf8)
        let exactLimitData = baseJSON + Data(repeating: 0x20, count: KontextConfigStore.maxConfigBytes - baseJSON.count)
        XCTAssertEqual(exactLimitData.count, KontextConfigStore.maxConfigBytes)
        try exactLimitData.write(to: fileURL)
        XCTAssertEqual(try store.load(), .default)

        // Restore custom config in cache before replacing with an oversized file.
        try store.save(custom)
        XCTAssertEqual(store.loadCached(), custom)

        let oversizedData = exactLimitData + Data([0x20])
        XCTAssertEqual(oversizedData.count, KontextConfigStore.maxConfigBytes + 1)
        try oversizedData.write(to: fileURL)

        XCTAssertEqual(store.loadCached(), custom)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .fileTooLarge)
        }

        // Also verify bounded read rejects an fd that grows past maxBytes after fstat.
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertThrowsError(try KontextConfigStore.readBounded(from: fd, maxBytes: KontextConfigStore.maxConfigBytes)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .fileTooLarge)
        }
    }

    func testAtomicRenameWithIdenticalMtimeAndSizeDetectsNewInode() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let tempURL = directory.appendingPathComponent("replacement.json")

        let configA = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: true)
        ])
        let configB = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ])

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let dataA = try encoder.encode(configA)
        let dataB = try encoder.encode(configB)
        XCTAssertEqual(dataA.count, dataB.count, "Test requires identical file sizes")

        try dataA.write(to: fileURL)
        let fixedTime = timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_000)
        var timesA = [fixedTime, fixedTime]
        XCTAssertEqual(utimensat(AT_FDCWD, fileURL.path, &timesA, 0), 0)

        var statA = stat()
        XCTAssertEqual(stat(fileURL.path, &statA), 0)

        let store = KontextConfigStore(fileURL: fileURL)
        XCTAssertEqual(store.loadCached(), configA)

        try dataB.write(to: tempURL)
        var timesB = [fixedTime, fixedTime]
        XCTAssertEqual(utimensat(AT_FDCWD, tempURL.path, &timesB, 0), 0)
        XCTAssertEqual(rename(tempURL.path, fileURL.path), 0)

        var statB = stat()
        XCTAssertEqual(stat(fileURL.path, &statB), 0)
        XCTAssertEqual(statA.st_mtimespec.tv_sec, statB.st_mtimespec.tv_sec)
        XCTAssertEqual(statA.st_mtimespec.tv_nsec, statB.st_mtimespec.tv_nsec)
        XCTAssertEqual(statA.st_size, statB.st_size)
        XCTAssertNotEqual(statA.st_ino, statB.st_ino)

        XCTAssertEqual(store.loadCached(), configB)
    }

    func testSaveInterleavedWithExternalReplacementDoesNotCacheWrongStamp() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")

        let configA = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: false)
        ])
        let configB = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false)
        ])

        let externalStore = KontextConfigStore(fileURL: fileURL)
        let storeA = KontextConfigStore(fileURL: fileURL) {
            try? externalStore.save(configB)
        }

        try storeA.save(configA)

        // Because storeA captured the stamp from its own written temp fd rather than
        // re-statting fileURL after rename, loadCached() detects externalStore's replacement.
        XCTAssertEqual(storeA.loadCached(), configB)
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
