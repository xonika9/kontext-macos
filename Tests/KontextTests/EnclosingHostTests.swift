import Foundation
import KontextCore
import XCTest

final class EnclosingHostTests: XCTestCase {
    func testAcceptsStandardKontextBundleLayout() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostStandard")
        let (appURL, extensionURL) = try makeHostBundle(in: root, appName: "Kontext.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
        let resolved = EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)
        XCTAssertEqual(resolved?.path, appURL.path)
    }

    func testAcceptsValidatedLayoutWhenOpeningInfoPlistIsDenied() throws {
        try XCTSkipIf(geteuid() == 0, "Root can read files with mode 000")
        let root = try makeTempDirectory(prefix: "EnclosingHostDenied")
        let (appURL, extensionURL) = try makeHostBundle(in: root, appName: "Kontext.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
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
        let (appURL, extensionURL) = try makeHostBundle(in: root, appName: "Kontext Beta.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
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

    func testRejectsSymlinkedComponents() throws {
        let appName = "Kontext.app"
        let extensionRelativePath = "Contents/PlugIns/KontextFinderSync.appex"
        let vectors: [(name: String, makeExtensionURL: (URL) throws -> URL)] = [
            ("app bundle", { root in
                let (realAppURL, _) = try self.makeHostBundle(in: root, appName: "RealKontext.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
                let symlinkAppURL = root.appending(path: appName, directoryHint: .isDirectory)
                try FileManager.default.createSymbolicLink(at: symlinkAppURL, withDestinationURL: realAppURL)
                return symlinkAppURL.appending(path: extensionRelativePath, directoryHint: .isDirectory)
            }),
            ("contents directory", { root in
                let (realAppURL, _) = try self.makeHostBundle(in: root, appName: "RealKontext.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
                let decoyAppURL = root.appending(path: appName, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: decoyAppURL, withIntermediateDirectories: true)
                let symlinkContentsURL = decoyAppURL.appending(path: "Contents", directoryHint: .isDirectory)
                try FileManager.default.createSymbolicLink(
                    at: symlinkContentsURL,
                    withDestinationURL: realAppURL.appending(path: "Contents", directoryHint: .isDirectory)
                )
                return symlinkContentsURL.appending(path: "PlugIns/KontextFinderSync.appex", directoryHint: .isDirectory)
            }),
            ("PlugIns directory", { root in
                let externalPlugInsURL = root.appending(path: "ExternalPlugIns", directoryHint: .isDirectory)
                let realExtensionURL = externalPlugInsURL.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: realExtensionURL, withIntermediateDirectories: true)
                let contentsURL = root.appending(path: "\(appName)/Contents", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
                try self.writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)
                let symlinkPlugInsURL = contentsURL.appending(path: "PlugIns", directoryHint: .isDirectory)
                try FileManager.default.createSymbolicLink(at: symlinkPlugInsURL, withDestinationURL: externalPlugInsURL)
                return symlinkPlugInsURL.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
            }),
            ("extension bundle", { root in
                let externalExtensionURL = root.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: externalExtensionURL, withIntermediateDirectories: true)
                let contentsURL = root.appending(path: "\(appName)/Contents", directoryHint: .isDirectory)
                let plugInsURL = contentsURL.appending(path: "PlugIns", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: plugInsURL, withIntermediateDirectories: true)
                try self.writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)
                let symlinkExtensionURL = plugInsURL.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
                try FileManager.default.createSymbolicLink(at: symlinkExtensionURL, withDestinationURL: externalExtensionURL)
                return symlinkExtensionURL
            }),
            ("Info.plist", { root in
                let (appURL, extensionURL) = try self.makeHostBundle(in: root, appName: appName, bundleIdentifier: nil)
                let externalPlistDir = root.appending(path: "ExternalPlist", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: externalPlistDir, withIntermediateDirectories: true)
                try self.writeInfoPlist(in: externalPlistDir, bundleIdentifier: KontextConstants.appBundleIdentifier)
                let symlinkPlistURL = appURL.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)
                let realPlistURL = externalPlistDir.appending(path: "Info.plist", directoryHint: .notDirectory)
                try FileManager.default.createSymbolicLink(at: symlinkPlistURL, withDestinationURL: realPlistURL)
                return extensionURL
            })
        ]

        for vector in vectors {
            let root = try makeTempDirectory(prefix: "EnclosingHostSymlink")
            let extensionURL = try vector.makeExtensionURL(root)
            XCTAssertNil(
                EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL),
                "Expected symlinked \(vector.name) to be rejected"
            )
        }
    }

    private func makeHostBundle(
        in root: URL,
        appName: String,
        bundleIdentifier: String?
    ) throws -> (appURL: URL, extensionURL: URL) {
        let appURL = root.appending(path: appName, directoryHint: .isDirectory)
        let contentsURL = appURL.appending(path: "Contents", directoryHint: .isDirectory)
        let extensionURL = contentsURL.appending(path: "PlugIns/KontextFinderSync.appex", directoryHint: .isDirectory)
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
        let data = try encodePlist(plist)
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        try data.write(to: infoPlistURL)
    }
}
