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

    func testHostLocatorAndExtensionDiscoverySelectIdentically() throws {
        let root = try makeTempDirectory(prefix: "VSCodeDiscoveryTests")
        let validApp = try makeMockAppBundle(
            in: root,
            name: "Valid.app",
            bundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        )
        let foreignApp = try makeMockAppBundle(
            in: root,
            name: "Foreign.app",
            bundleIdentifier: "com.example.Foreign"
        )
        let staleApp = root.appendingPathComponent("Missing.app", isDirectory: true)
        let regularFile = root.appendingPathComponent("Regular.app", isDirectory: false)
        try Data("plain".utf8).write(to: regularFile)

        let cases: [(launch: URL?, fallback: URL, expected: URL?)] = [
            (validApp, foreignApp, validApp),
            (staleApp, validApp, validApp),
            (foreignApp, validApp, validApp),
            (regularFile, regularFile, nil),
            (nil, foreignApp, nil)
        ]

        for scenario in cases {
            let discovery = VSCodeDiscovery(
                fallbackApplicationURL: scenario.fallback,
                launchServicesLookup: { _ in scenario.launch }
            )
            let hostLocator = VSCodeLocator(discovery: discovery)
            XCTAssertEqual(hostLocator.locateVSCode(), scenario.expected)
            XCTAssertEqual(hostLocator.locateVSCode(), discovery.locateApplication())
            XCTAssertEqual(hostLocator.isInstalled, scenario.expected != nil)
        }
    }

    func testFinderSyncDelegatesLookupToVSCodeDiscovery() throws {
        let finderSyncURL = repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/FinderSync.swift")
        let source = try String(contentsOf: finderSyncURL, encoding: .utf8)
        XCTAssertTrue(source.contains("VSCodeDiscovery"))
        XCTAssertFalse(source.contains("urlForApplication(withBundleIdentifier:"))
        XCTAssertFalse(source.contains("vsCodeFallbackApplicationPath"))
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
