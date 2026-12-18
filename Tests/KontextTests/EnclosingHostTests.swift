import Foundation
import KontextCore
import XCTest

final class EnclosingHostTests: XCTestCase {
    func testAcceptsStandardKontextBundleLayout() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostStandard")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )

        let resolved = EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)
        XCTAssertEqual(resolved?.path, appURL.path)
    }

    func testAcceptsValidatedLayoutWhenOpeningInfoPlistIsDenied() throws {
        try XCTSkipIf(geteuid() == 0, "Root can read files with mode 000")
        let root = try makeTempDirectory(prefix: "EnclosingHostDenied")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )
        let path = appURL.appendingPathComponent("Contents/Info.plist").path
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(chmod(path, 0), 0)
        defer { XCTAssertEqual(chmod(path, permissions.uint16Value), 0) }
        XCTAssertEqual(access(path, R_OK), -1)
        XCTAssertEqual(errno, EACCES)
        XCTAssertEqual(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)?.path, appURL.path)
    }

    func testAcceptsRenamedHostAppBundleWithExpectedIdentifier() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostRenamed")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext Beta.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )

        let resolved = EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)
        XCTAssertEqual(resolved?.path, appURL.path)
    }

    func testRejectsWrongNestingStructure() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostNesting")
        let appURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let wrongDirURL = contentsURL.appendingPathComponent("Extensions", isDirectory: true)
        let extensionURL = wrongDirURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)

        try FileManager.default.createDirectory(at: extensionURL, withIntermediateDirectories: true)
        try writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))

        let shallowExtensionURL = contentsURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: shallowExtensionURL, withIntermediateDirectories: true)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: shallowExtensionURL))

        let plugInsURL = contentsURL.appendingPathComponent("PlugIns", isDirectory: true)
        let nonAppexURL = plugInsURL.appendingPathComponent("KontextFinderSync.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: nonAppexURL, withIntermediateDirectories: true)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: nonAppexURL))
    }

    func testRejectsForeignBundleIdentifier() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostForeignID")
        let (_, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: "com.example.ForeignApp"
        )

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))
    }

    func testRejectsMissingOrMalformedInfoPlist() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostMissingPlist")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: nil
        )

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))

        let infoPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        try Data("not-a-plist".utf8).write(to: infoPlistURL)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))
    }

    func testRejectsSymlinkedAppBundleDirectory() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostSymlinkApp")
        let (realAppURL, _) = try makeHostBundle(
            in: root,
            appName: "RealKontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )
        let symlinkAppURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkAppURL, withDestinationURL: realAppURL)

        let extensionThroughSymlink = symlinkAppURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("PlugIns", isDirectory: true)
            .appendingPathComponent("KontextFinderSync.appex", isDirectory: true)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionThroughSymlink))
    }

    func testRejectsSymlinkedContentsDirectory() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostSymlinkContents")
        let (realAppURL, _) = try makeHostBundle(
            in: root,
            appName: "RealKontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )
        let decoyAppURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        try FileManager.default.createDirectory(at: decoyAppURL, withIntermediateDirectories: true)

        let symlinkContentsURL = decoyAppURL.appendingPathComponent("Contents", isDirectory: true)
        let realContentsURL = realAppURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkContentsURL, withDestinationURL: realContentsURL)

        let extensionURL = symlinkContentsURL
            .appendingPathComponent("PlugIns", isDirectory: true)
            .appendingPathComponent("KontextFinderSync.appex", isDirectory: true)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))
    }

    func testRejectsSymlinkedPlugInsDirectory() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostSymlinkPlugIns")
        let externalPlugInsURL = root.appendingPathComponent("ExternalPlugIns", isDirectory: true)
        let realExtensionURL = externalPlugInsURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: realExtensionURL, withIntermediateDirectories: true)

        let appURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        try writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)

        let symlinkPlugInsURL = contentsURL.appendingPathComponent("PlugIns", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkPlugInsURL, withDestinationURL: externalPlugInsURL)

        let extensionURL = symlinkPlugInsURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))
    }

    func testRejectsSymlinkedExtensionBundle() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostSymlinkAppex")
        let externalExtensionURL = root.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: externalExtensionURL, withIntermediateDirectories: true)

        let appURL = root.appendingPathComponent("Kontext.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let plugInsURL = contentsURL.appendingPathComponent("PlugIns", isDirectory: true)
        try FileManager.default.createDirectory(at: plugInsURL, withIntermediateDirectories: true)
        try writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)

        let symlinkExtensionURL = plugInsURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkExtensionURL, withDestinationURL: externalExtensionURL)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: symlinkExtensionURL))
    }

    func testRejectsSymlinkedInfoPlist() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostSymlinkPlist")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: nil
        )
        let externalPlistDir = root.appendingPathComponent("ExternalPlist", isDirectory: true)
        try FileManager.default.createDirectory(at: externalPlistDir, withIntermediateDirectories: true)
        try writeInfoPlist(in: externalPlistDir, bundleIdentifier: KontextConstants.appBundleIdentifier)

        let symlinkPlistURL = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        let realPlistURL = externalPlistDir.appendingPathComponent("Info.plist", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlinkPlistURL, withDestinationURL: realPlistURL)

        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL))
    }

    private func makeHostBundle(
        in root: URL,
        appName: String,
        bundleIdentifier: String?
    ) throws -> (appURL: URL, extensionURL: URL) {
        let appURL = root.appendingPathComponent(appName, isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let plugInsURL = contentsURL.appendingPathComponent("PlugIns", isDirectory: true)
        let extensionURL = plugInsURL.appendingPathComponent("KontextFinderSync.appex", isDirectory: true)

        try FileManager.default.createDirectory(at: extensionURL, withIntermediateDirectories: true)
        if let bundleIdentifier {
            try writeInfoPlist(in: contentsURL, bundleIdentifier: bundleIdentifier)
        }
        return (appURL, extensionURL)
    }

    private func writeInfoPlist(in contentsURL: URL, bundleIdentifier: String) throws {
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundlePackageType": "APPL"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        try data.write(to: infoPlistURL)
    }
}
