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

    func testDecodeNormalizesUnknownDuplicateAndMissingKnownActions() throws {
        func config(_ entries: [(ActionID, Bool)]) -> KontextConfig {
            KontextConfig(actions: entries.map { ActionEntry(id: $0.0, isEnabled: $0.1) })
        }
        let cases: [(name: String, json: String, expected: KontextConfig)] = [
            (
                "unknown IDs and missing known actions",
                #"{"schemaVersion":1,"actions":[{"id":"futureAction","isEnabled":true},{"id":"openInVSCode","isEnabled":false},{"id":"copyPath","isEnabled":false},{"id":{},"isEnabled":true}]}"#,
                config([(.openInVSCode, false), (.copyPath, false), (.createFile, false)])
            ),
            (
                "duplicates and invalid enabled values",
                #"{"schemaVersion":1,"actions":[{"id":"copyPath"},{"id":"copyPath","isEnabled":true},{"id":"createFile","isEnabled":"yes"}]}"#,
                config([(.copyPath, true), (.createFile, false), (.openInVSCode, true)])
            ),
            ("empty actions array", #"{"actions": []}"#, .default),
            (
                "unknown entries alongside a known action",
                #"{"actions":[{"id":"futureAction","isEnabled":true},"unexpectedEntry",{"id":"createFile","isEnabled":true}]}"#,
                config([(.createFile, true), (.copyPath, true), (.openInVSCode, true)])
            )
        ]

        for testCase in cases {
            let config = try JSONDecoder().decode(KontextConfig.self, from: Data(testCase.json.utf8))
            XCTAssertEqual(config.schemaVersion, KontextConfig.currentSchemaVersion, testCase.name)
            XCTAssertEqual(config, testCase.expected, testCase.name)
        }
    }

    func testCacheRetainsLastValidConfigAcrossCorruptionAndPicksUpReplacement() throws {
        for invalidateBeforeCorruption in [false, true] {
            let directory = try makeTempDirectory()
            let fileURL = directory.appendingPathComponent("config.json")
            let store = KontextConfigStore(fileURL: fileURL)
            let first = KontextConfig(actions: [
                ActionEntry(id: .openInVSCode, isEnabled: false),
                ActionEntry(id: .copyPath, isEnabled: true),
                ActionEntry(id: .createFile, isEnabled: true)
            ])
            try store.save(first)
            XCTAssertEqual(store.loadCached(), first)

            if invalidateBeforeCorruption {
                store.invalidateCacheStamp()
            }
            try Data("{ definitely not valid json".utf8).write(to: fileURL)
            XCTAssertEqual(store.loadCached(), first)
            XCTAssertEqual(store.loadCached(), first)

            let second = KontextConfig(actions: [
                ActionEntry(id: .createFile, isEnabled: false),
                ActionEntry(id: .copyPath, isEnabled: true),
                ActionEntry(id: .openInVSCode, isEnabled: true)
            ])
            try KontextConfigStore(fileURL: fileURL).save(second)
            XCTAssertEqual(store.loadCached(), second)
        }
    }

    func testCorruptOrMissingFileFallsBackToDefaultsOnColdRead() throws {
        let directory = try makeTempDirectory()
        let corruptURL = directory.appendingPathComponent("config.json")
        try Data("not json at all".utf8).write(to: corruptURL)
        XCTAssertEqual(KontextConfigStore(fileURL: corruptURL).loadCached(), .default)

        let missingURL = directory.appendingPathComponent("missing/config.json")
        XCTAssertEqual(KontextConfigStore(fileURL: missingURL).loadCached(), .default)
    }

    func testDeletingConfigResetsWarmCacheToDefaultAndReloadsWhenRecreated() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        let first = KontextConfig(actions: [
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ])
        try store.save(first)
        XCTAssertEqual(store.loadCached(), first)

        try FileManager.default.removeItem(at: fileURL)
        XCTAssertEqual(store.loadCached(), .default)

        // Confirm the warm cache was cleared (a subsequent corrupt file does not resurrect the deleted config).
        try Data("{ not valid json".utf8).write(to: fileURL)
        XCTAssertEqual(store.loadCached(), .default)

        // Recreating the file loads the fresh config without needing manual invalidation.
        let second = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false)
        ])
        try KontextConfigStore(fileURL: fileURL).save(second)
        XCTAssertEqual(store.loadCached(), second)
    }

    func testSaveCreatesLeafSupportDirectoryWith0700And0600ConfigWithoutChangingParentPermissions() throws {
        let root = try makeTempDirectory()
        let parent = root.appendingPathComponent("Parent", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)

        let supportDir = parent.appendingPathComponent("Kontext", isDirectory: true)
        let fileURL = supportDir.appendingPathComponent("config.json", isDirectory: false)
        let store = KontextConfigStore(fileURL: fileURL)

        let previousMask = umask(0o000)
        defer { umask(previousMask) }

        try store.save(.default)

        let parentMode = try posixPermissions(at: parent)
        let supportMode = try posixPermissions(at: supportDir)
        let configMode = try posixPermissions(at: fileURL)

        XCTAssertEqual(parentMode, 0o755, "Parent directory permissions must not be modified")
        XCTAssertEqual(supportMode, 0o700, "Freshly created support directory must be 0700 even under permissive umask")
        XCTAssertEqual(configMode, 0o600, "Saved config file must be 0600 even under permissive umask")
    }

    func testSaveRejectsSymlinkedSupportDirectoryWithoutModifyingTarget() throws {
        let root = try makeTempDirectory()
        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetDir.path)
        let sentinel = targetDir.appendingPathComponent("sentinel.txt")
        try Data("keep".utf8).write(to: sentinel)

        let symlinkDir = root.appendingPathComponent("Kontext", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)

        let store = KontextConfigStore(fileURL: symlinkDir.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try store.save(.default)) { error in
            XCTAssertEqual(error as? KontextPrivateDirectoryError, .invalidDirectory)
        }

        let targetMode = try posixPermissions(at: targetDir)
        XCTAssertEqual(targetMode, 0o755, "Symlink target permissions must not be modified")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: targetDir.path), ["sentinel.txt"])
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "keep")
    }

    func testSaveRejectsTempNameCollisionAndPreservesExistingConfig() throws {
        let root = try makeTempDirectory()
        let supportDir = root.appendingPathComponent("Kontext", isDirectory: true)
        let fileURL = supportDir.appendingPathComponent("config.json", isDirectory: false)

        var original = KontextConfig.default
        original.actions[0].isEnabled = false
        let initialStore = KontextConfigStore(fileURL: fileURL)
        try initialStore.save(original)

        let collidingTemp = supportDir.appendingPathComponent(".config.json.fixed-collision.tmp", isDirectory: false)
        try Data("preexisting-temp".utf8).write(to: collidingTemp)

        var updated = KontextConfig.default
        updated.actions[1].isEnabled = false
        let collidingStore = KontextConfigStore(
            fileURL: fileURL,
            tempNameGenerator: { "fixed-collision" }
        )

        XCTAssertThrowsError(try collidingStore.save(updated)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .writeFailed(EEXIST))
        }

        XCTAssertEqual(try initialStore.load(), original, "Existing config.json must remain untouched on temp collision")
        XCTAssertEqual(
            try String(contentsOf: collidingTemp, encoding: .utf8),
            "preexisting-temp",
            "Pre-existing colliding temp file must not be overwritten or unlinked"
        )
    }

    func testMalformedActionsContainerThrowsOnDecodePreservesWarmCacheAndDefaultsOnColdStore() throws {
        let payloads = [
            "{}",
            #"{"actions": {}}"#,
            #"{"actions": "oops"}"#,
            #"{"actions": null}"#
        ]

        let custom = KontextConfig(actions: [
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false)
        ])

        for payload in payloads {
            let data = Data(payload.utf8)
            XCTAssertThrowsError(
                try JSONDecoder().decode(KontextConfig.self, from: data),
                "Expected decode failure for payload: \(payload)"
            )

            let directory = try makeTempDirectory()
            let fileURL = directory.appendingPathComponent("config.json")
            let warmStore = KontextConfigStore(fileURL: fileURL)

            try warmStore.save(custom)
            XCTAssertEqual(warmStore.loadCached(), custom)

            try data.write(to: fileURL)

            XCTAssertThrowsError(
                try warmStore.load(),
                "Expected direct load failure for payload: \(payload)"
            )
            XCTAssertEqual(
                warmStore.loadCached(),
                custom,
                "Warm cache should retain last valid config for payload: \(payload)"
            )

            let coldStore = KontextConfigStore(fileURL: fileURL)
            XCTAssertEqual(
                coldStore.loadCached(),
                .default,
                "Cold store should fall back to defaults for payload: \(payload)"
            )
        }
    }

    func testSaveNormalizesDuplicateAndIncompleteActionListsAcrossDiskAndCache() throws {
        let cases: [(input: [ActionEntry], expected: [ActionEntry])] = [
            (
                input: [
                    ActionEntry(id: .createFile, isEnabled: true),
                    ActionEntry(id: .createFile, isEnabled: false)
                ],
                expected: [
                    ActionEntry(id: .createFile, isEnabled: true),
                    ActionEntry(id: .copyPath, isEnabled: true),
                    ActionEntry(id: .openInVSCode, isEnabled: true)
                ]
            ),
            (
                input: [
                    ActionEntry(id: .openInVSCode, isEnabled: false)
                ],
                expected: [
                    ActionEntry(id: .openInVSCode, isEnabled: false),
                    ActionEntry(id: .copyPath, isEnabled: true),
                    ActionEntry(id: .createFile, isEnabled: false)
                ]
            )
        ]

        for testCase in cases {
            let directory = try makeTempDirectory()
            let fileURL = directory.appendingPathComponent("config.json")
            let store = KontextConfigStore(fileURL: fileURL)
            let expected = KontextConfig(actions: testCase.expected)

            try store.save(KontextConfig(actions: testCase.input))

            XCTAssertEqual(store.loadCached(), expected)
            XCTAssertEqual(try store.load(), expected)

            let freshStore = KontextConfigStore(fileURL: fileURL)
            XCTAssertEqual(freshStore.loadCached(), expected)

            let diskData = try Data(contentsOf: fileURL)
            let directDecoded = try JSONDecoder().decode(KontextConfig.self, from: diskData)
            XCTAssertEqual(directDecoded, expected)

            let rawObject = try XCTUnwrap(JSONSerialization.jsonObject(with: diskData) as? [String: Any])
            let rawActions = try XCTUnwrap(rawObject["actions"] as? [[String: Any]])
            XCTAssertEqual(rawActions.count, expected.actions.count)
        }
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

        try store.save(custom)
        XCTAssertEqual(store.loadCached(), custom)

        let oversizedData = exactLimitData + Data([0x20])
        XCTAssertEqual(oversizedData.count, KontextConfigStore.maxConfigBytes + 1)
        try oversizedData.write(to: fileURL)

        XCTAssertEqual(store.loadCached(), custom)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .fileTooLarge)
        }
    }

    func testReadBoundedRejectsDescriptorExceedingMaxBytes() throws {
        let fileURL = try makeTempDirectory().appendingPathComponent("config.json")
        try Data(repeating: 0x20, count: KontextConfigStore.maxConfigBytes + 1).write(to: fileURL)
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
        let storeA = KontextConfigStore(fileURL: fileURL, onAfterRenameForTesting: {
            try? externalStore.save(configB)
        })

        try storeA.save(configA)

        // Because storeA captured the stamp from its own written temp fd rather than
        // re-statting fileURL after rename, loadCached() detects externalStore's replacement.
        XCTAssertEqual(storeA.loadCached(), configB)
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

    func testSaveRefusesToOverwriteOversizedConfigAndPreservesExactBytes() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let newerJSON = Data("{\"schemaVersion\":2,\"actions\":[]}".utf8)
        let oversizedData = newerJSON
            + Data(repeating: 0x20, count: KontextConfigStore.maxConfigBytes + 1 - newerJSON.count)
        try oversizedData.write(to: fileURL)

        XCTAssertThrowsError(try KontextConfigStore(fileURL: fileURL).save(.default)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .fileTooLarge)
        }

        XCTAssertEqual(try Data(contentsOf: fileURL), oversizedData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["config.json"])
    }

    func testSaveRefusesToReplaceSymlinkedConfigAndPreservesLinkAndTarget() throws {
        let root = try makeTempDirectory()
        let directory = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let targetURL = root.appendingPathComponent("external.json")
        let targetData = Data("{\"schemaVersion\":1,\"actions\":[]}".utf8)
        try targetData.write(to: targetURL)
        let fileURL = directory.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: targetURL)

        XCTAssertThrowsError(try KontextConfigStore(fileURL: fileURL).save(.default)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .openFailed(ELOOP))
        }

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path),
            targetURL.path
        )
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["config.json"])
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
            replaceFile: { _, _, _ in EIO }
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

    func testForeignOwnedConfigIsRejectedOnLoadLoadCachedAndSave() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let foreignUID = getuid() &+ 1

        let initial = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ])
        let updated = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true)
        ])
        let attempted = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: false)
        ])

        let warmForeignStore = KontextConfigStore(
            fileURL: fileURL,
            expectedOwnerUID: foreignUID
        )
        // Creating a missing file warms the cache; subsequent access sees the existing file as foreign-owned.
        try warmForeignStore.save(initial)

        let ownerStore = KontextConfigStore(fileURL: fileURL)
        try ownerStore.save(updated)
        let updatedBytes = try Data(contentsOf: fileURL)

        XCTAssertThrowsError(try warmForeignStore.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .unexpectedOwner)
        }
        XCTAssertEqual(warmForeignStore.loadCached(), initial)
        warmForeignStore.invalidateCacheStamp()
        XCTAssertEqual(warmForeignStore.loadCached(), initial)

        XCTAssertThrowsError(try warmForeignStore.save(attempted)) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .unexpectedOwner)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), updatedBytes)
        XCTAssertEqual(warmForeignStore.loadCached(), initial)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["config.json"])

        let coldForeignStore = KontextConfigStore(
            fileURL: fileURL,
            expectedOwnerUID: foreignUID
        )
        XCTAssertThrowsError(try coldForeignStore.load()) { error in
            XCTAssertEqual(error as? KontextConfigStoreError, .unexpectedOwner)
        }
        XCTAssertEqual(coldForeignStore.loadCached(), .default)
    }

    func testOwnedConfigWithWiderPermissionsRemainsReadable() throws {
        let directory = try makeTempDirectory()
        let fileURL = directory.appendingPathComponent("config.json")
        let store = KontextConfigStore(fileURL: fileURL)

        let config = KontextConfig(actions: [
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: true)
        ])
        try store.save(config)
        XCTAssertEqual(chmod(fileURL.path, 0o644), 0)

        let freshStore = KontextConfigStore(fileURL: fileURL)
        XCTAssertEqual(try freshStore.load(), config)
        XCTAssertEqual(freshStore.loadCached(), config)
        XCTAssertEqual(try posixPermissions(at: fileURL), 0o644)
    }
}
