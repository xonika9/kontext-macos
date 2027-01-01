import Darwin
import Foundation
import XCTest
@testable import Kontext
import KontextCore

final class VSCodeDiscoveryTests: XCTestCase {
    func testAcceptsBundleWhenStatIsDenied() throws {
        try XCTSkipIf(geteuid() == 0)
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let url = root.appendingPathComponent("Editor.app", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertEqual(chmod(root.path, 0), 0)
        defer { chmod(root.path, 0o700) }
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), -1)
        XCTAssertTrue(errno == EACCES || errno == EPERM)
        XCTAssertTrue(VSCodeDiscovery.defaultValidateBundle(
            at: url, expectedBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ))
    }

    func testAcceptsValidLaunchServicesBundleAndPrefersItOverFallback() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let launchServicesApp = try makeMockAppBundle(
            in: root,
            name: "LaunchServicesVSCode.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let fallbackApp = try makeMockAppBundle(
            in: root,
            name: "FallbackVSCode.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: fallbackApp,
            launchServicesLookup: { _ in launchServicesApp }
        )

        XCTAssertEqual(discovery.locateApplication(), launchServicesApp)
    }

    func testRejectsStaleLaunchServicesPathAndFallsThroughToValidFallback() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let staleApp = root.appendingPathComponent("RemovedVSCode.app", isDirectory: true)
        let fallbackApp = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: fallbackApp,
            launchServicesLookup: { _ in staleApp }
        )

        XCTAssertEqual(discovery.locateApplication(), fallbackApp)
    }

    func testRejectsRegularFileAtFallbackAndLaunchServicesPaths() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let regularLaunchFile = root.appendingPathComponent("NotABundle.app", isDirectory: false)
        let regularFallbackFile = root.appendingPathComponent("Visual Studio Code.app", isDirectory: false)
        try Data("not an app".utf8).write(to: regularLaunchFile)
        try Data("not an app".utf8).write(to: regularFallbackFile)

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: regularFallbackFile,
            launchServicesLookup: { _ in regularLaunchFile }
        )

        XCTAssertNil(discovery.locateApplication())
    }

    func testRejectsBundleWithForeignBundleIdentifier() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let foreignLaunchApp = try makeMockAppBundle(
            in: root,
            name: "ForeignLaunch.app",
            bundleIdentifier: "com.example.NotVSCode"
        )
        let foreignFallbackApp = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: "com.example.AnotherApp"
        )

        let rejectedBoth = VSCodeDiscovery(
            fallbackApplicationURL: foreignFallbackApp,
            launchServicesLookup: { _ in foreignLaunchApp }
        )
        XCTAssertNil(rejectedBoth.locateApplication())

        let validFallbackApp = try makeMockAppBundle(
            in: root,
            name: "ValidFallback.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let fellThroughToValidFallback = VSCodeDiscovery(
            fallbackApplicationURL: validFallbackApp,
            launchServicesLookup: { _ in foreignLaunchApp }
        )
        XCTAssertEqual(fellThroughToValidFallback.locateApplication(), validFallbackApp)
    }

    func testRejectsDirectoryMissingInfoPlist() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let emptyAppDir = root.appendingPathComponent("Visual Studio Code.app", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyAppDir, withIntermediateDirectories: true)

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: emptyAppDir,
            launchServicesLookup: { _ in nil }
        )

        XCTAssertNil(discovery.locateApplication())
    }

    func testAcceptsExistingBundleWhenInfoPlistIsUnreadableDueToPermissions() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses POSIX file read permission checks")

        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let infoPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: infoPlistURL.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: infoPlistURL.path)
        }

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: appURL,
            launchServicesLookup: { _ in nil }
        )

        XCTAssertEqual(discovery.locateApplication(), appURL)
    }

    func testRejectsSymlinkedAndOversizedInfoPlist() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let realPlist = root.appendingPathComponent("RealInfo.plist")
        try encodePlist([
            "CFBundleIdentifier": KontextConstants.vsCodeBundleIdentifier
        ]).write(to: realPlist)

        let symlinkApp = root.appendingPathComponent("Symlink.app", isDirectory: true)
        let symlinkContents = symlinkApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkContents, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkContents.appendingPathComponent("Info.plist"),
            withDestinationURL: realPlist
        )
        XCTAssertFalse(VSCodeDiscovery.defaultValidateBundle(
            at: symlinkApp,
            expectedBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ))

        let largeApp = root.appendingPathComponent("Large.app", isDirectory: true)
        let largeContents = largeApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: largeContents, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 1024 * 1024 + 1).write(
            to: largeContents.appendingPathComponent("Info.plist")
        )
        XCTAssertFalse(VSCodeDiscovery.defaultValidateBundle(
            at: largeApp,
            expectedBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ))
    }

    func testHostLocatorDelegatesToVSCodeDiscovery() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let validApp = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: validApp,
            launchServicesLookup: { _ in nil }
        )
        let hostLocator = VSCodeLocator(discovery: discovery)
        XCTAssertEqual(hostLocator.locateVSCode(), discovery.locateApplication())
        XCTAssertEqual(hostLocator.locateVSCode(), validApp)
        XCTAssertTrue(hostLocator.isInstalled)

        let missingDiscovery = VSCodeDiscovery(
            fallbackApplicationURL: root.appendingPathComponent("Missing.app", isDirectory: true),
            launchServicesLookup: { _ in nil }
        )
        let missingLocator = VSCodeLocator(discovery: missingDiscovery)
        XCTAssertEqual(missingLocator.locateVSCode(), missingDiscovery.locateApplication())
        XCTAssertNil(missingLocator.locateVSCode())
        XCTAssertFalse(missingLocator.isInstalled)
    }

    func testFinderSyncDelegatesLookupToVSCodeDiscovery() throws {
        let finderSyncURL = repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        let source = try String(contentsOf: finderSyncURL, encoding: .utf8)
        XCTAssertTrue(source.contains("VSCodeDiscovery"))
        XCTAssertFalse(source.contains("urlForApplication(withBundleIdentifier:"))
        XCTAssertFalse(source.contains("vsCodeFallbackApplicationPath"))
    }

    func testDiscoveryCacheSkipsRepeatedLookupsWhileBundleStampMatches() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: root.appendingPathComponent("MissingFallback.app", isDirectory: true),
            launchServicesLookup: { _ in
                counter.increment()
                return appURL
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        cache.invalidate()
        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 2)
    }

    func testDiscoveryCacheRediscoversWhenBundleIsRemoved() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let launchApp = try makeMockAppBundle(
            in: root,
            name: "LaunchVSCode.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let fallbackApp = try makeMockAppBundle(
            in: root,
            name: "FallbackVSCode.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: fallbackApp,
            launchServicesLookup: { _ in
                counter.increment()
                return launchApp
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), launchApp)
        XCTAssertEqual(counter.value, 1)

        try FileManager.default.removeItem(at: launchApp)

        XCTAssertEqual(cache.locateApplication(), fallbackApp)
        XCTAssertEqual(counter.value, 2)

        XCTAssertEqual(cache.locateApplication(), fallbackApp)
        XCTAssertEqual(counter.value, 2)
    }

    func testDiscoveryCacheRediscoversWhenBundleIsReplacedAtSamePath() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: appURL,
            launchServicesLookup: { _ in
                counter.increment()
                return appURL
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        // Replace the bundle directory at the same path with a different inode and valid bundle ID.
        let movedAside = root.appendingPathComponent("OldVSCode.app", isDirectory: true)
        try FileManager.default.moveItem(at: appURL, to: movedAside)
        _ = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 2)

        // Replace again at the same path with a foreign bundle identifier.
        let movedSecond = root.appendingPathComponent("SecondVSCode.app", isDirectory: true)
        try FileManager.default.moveItem(at: appURL, to: movedSecond)
        _ = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: "com.example.NotVSCode"
        )
        XCTAssertNil(cache.locateApplication())
        XCTAssertEqual(counter.value, 3)
    }

    func testDiscoveryCacheRediscoversWhenInfoPlistIsUpdatedInPlace() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: appURL,
            launchServicesLookup: { _ in
                counter.increment()
                return appURL
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        let infoPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        let updatedData = try encodePlist([
            "CFBundleIdentifier": "com.example.NotVSCode",
            "CFBundleName": "Not VS Code"
        ])
        try updatedData.write(to: infoPlistURL)

        XCTAssertNil(cache.locateApplication())
        XCTAssertEqual(counter.value, 2)
    }

    func testDiscoveryCacheDoesNotPermanentlyCacheNil() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = root.appendingPathComponent("Visual Studio Code.app", isDirectory: true)
        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: appURL,
            launchServicesLookup: { _ in
                counter.increment()
                return nil
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertNil(cache.locateApplication())
        XCTAssertEqual(counter.value, 1)

        XCTAssertNil(cache.locateApplication())
        XCTAssertEqual(counter.value, 2)

        _ = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 3)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 3)
    }

    func testDiscoveryCacheDoesNotOverwriteCachedBundleWhenEarlierReadFinishesLate() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appA = try makeMockAppBundle(
            in: root,
            name: "VSCodeA.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let appB = try makeMockAppBundle(
            in: root,
            name: "VSCodeB.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )

        assertOverlappingReadDoesNotClobberNewerCacheEntry(
            root: root,
            firstLookupResult: appA,
            secondLookupResult: appB
        )
    }

    func testDiscoveryCacheDoesNotClearCachedBundleWhenEarlierNilReadFinishesLate() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appB = try makeMockAppBundle(
            in: root,
            name: "VSCodeB.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )

        assertOverlappingReadDoesNotClobberNewerCacheEntry(
            root: root,
            firstLookupResult: nil,
            secondLookupResult: appB
        )
    }

    func testDiscoveryCacheCachesBundleWhenInfoPlistIsUnreadable() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses POSIX file read permission checks")

        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = try makeMockAppBundle(
            in: root,
            name: "Visual Studio Code.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let infoPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: infoPlistURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: infoPlistURL.path)
        }

        if case .regularFile = VSCodeDiscovery.bundleStamp(for: appURL)?.infoPlist {
            // Expected: lstat succeeds on the regular file even when open fails with EACCES/EPERM.
        } else {
            XCTFail("Expected .regularFile Info.plist stamp for unreadable Info.plist")
        }

        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: root.appendingPathComponent("MissingFallback.app", isDirectory: true),
            launchServicesLookup: { _ in
                counter.increment()
                return appURL
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)
    }

    func testDiscoveryCacheDoesNotCacheBundleWhenStatIsDenied() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses POSIX file read permission checks")

        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let appURL = root.appendingPathComponent("Editor.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: false)

        XCTAssertEqual(chmod(root.path, 0), 0)
        defer { _ = chmod(root.path, 0o700) }

        var st = stat()
        XCTAssertEqual(stat(appURL.path, &st), -1)
        XCTAssertTrue(errno == EACCES || errno == EPERM)

        let counter = LookupCounter()
        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: root.appendingPathComponent("MissingFallback.app", isDirectory: true),
            launchServicesLookup: { _ in
                counter.increment()
                return appURL
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 1)

        XCTAssertEqual(cache.locateApplication(), appURL)
        XCTAssertEqual(counter.value, 2)
    }

    private func assertOverlappingReadDoesNotClobberNewerCacheEntry(
        root: URL,
        firstLookupResult: URL?,
        secondLookupResult: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let lookupCount = LockedTestState(0)
        let firstLookupEntered = DispatchSemaphore(value: 0)
        let allowFirstLookupToFinish = DispatchSemaphore(value: 0)
        let firstLookupDone = DispatchSemaphore(value: 0)

        let discovery = VSCodeDiscovery(
            fallbackApplicationURL: root.appendingPathComponent("MissingFallback.app", isDirectory: true),
            launchServicesLookup: { _ in
                let call = lookupCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    firstLookupEntered.signal()
                    _ = allowFirstLookupToFinish.wait(timeout: .now() + 5)
                    return firstLookupResult
                }
                return secondLookupResult
            }
        )
        let cache = VSCodeDiscoveryCache(discovery: discovery)

        let firstResult = LockedTestState<URL?>(nil)
        DispatchQueue.global().async {
            let located = cache.locateApplication()
            firstResult.withLock { $0 = located }
            firstLookupDone.signal()
        }

        var releasedFirstLookup = false
        var joinedFirstLookup = false
        defer {
            if !releasedFirstLookup {
                allowFirstLookupToFinish.signal()
            }
            if !joinedFirstLookup {
                _ = firstLookupDone.wait(timeout: .now() + 5)
            }
        }

        guard firstLookupEntered.wait(timeout: .now() + 5) == .success else {
            XCTFail("First lookup never entered LaunchServices lookup", file: file, line: line)
            return
        }

        XCTAssertEqual(cache.locateApplication(), secondLookupResult, file: file, line: line)
        XCTAssertEqual(lookupCount.value, 2, file: file, line: line)

        releasedFirstLookup = true
        allowFirstLookupToFinish.signal()

        joinedFirstLookup = true
        XCTAssertEqual(firstLookupDone.wait(timeout: .now() + 5), .success, file: file, line: line)
        XCTAssertEqual(firstResult.value, firstLookupResult, file: file, line: line)

        XCTAssertEqual(cache.locateApplication(), secondLookupResult, file: file, line: line)
        XCTAssertEqual(lookupCount.value, 2, file: file, line: line)
    }

    private final class LookupCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.withLock { count }
        }

        func increment() {
            lock.withLock { count += 1 }
        }
    }

    private func makeMockAppBundle(
        in directory: URL,
        name: String,
        bundleIdentifier: String
    ) throws -> URL {
        let appURL = directory.appendingPathComponent(name, isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleName": name
        ]
        let data = try encodePlist(plist)
        try data.write(to: contentsURL.appendingPathComponent("Info.plist", isDirectory: false))
        return appURL
    }
}
