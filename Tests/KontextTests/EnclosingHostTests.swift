import Foundation
import KontextCore
import XCTest

final class EnclosingHostTests: XCTestCase {
    func testAcceptsStandardKontextBundleLayout() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostStandard")
        let (appURL, extensionURL) = try makeHostBundle(in: root, appName: "Kontext.app", bundleIdentifier: KontextConstants.appBundleIdentifier)
        let resolved = EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)
        XCTAssertEqual(resolved?.isFileURL, true)
        XCTAssertEqual(resolved?.path, appURL.path)
    }

    func testAcceptsExtensionURLWithTrailingSlashes() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostTrailingSlash")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )
        let trailingSlashURL = URL(fileURLWithPath: extensionURL.path + "///", isDirectory: true)
        let resolved = EnclosingHost.hostAppURL(forExtensionBundleAt: trailingSlashURL)
        XCTAssertEqual(resolved?.isFileURL, true)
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
        XCTAssertEqual(resolved?.isFileURL, true)
        XCTAssertEqual(resolved?.path, appURL.path)
    }

    func testRejectsNonFileURLs() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostNonFile")
        let (_, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )

        var httpsComponents = URLComponents()
        httpsComponents.scheme = "https"
        httpsComponents.host = "example.com"
        httpsComponents.path = extensionURL.path

        var ftpComponents = URLComponents()
        ftpComponents.scheme = "ftp"
        ftpComponents.host = "example.com"
        ftpComponents.path = extensionURL.path

        let vectors: [(name: String, url: URL)] = [
            ("https URL with valid bundle path", try XCTUnwrap(httpsComponents.url)),
            ("kontext scheme URL", try XCTUnwrap(URL(string: "kontext://run?action=copy&target=%2Ftmp%2Ffile"))),
            ("ftp URL with valid bundle path", try XCTUnwrap(ftpComponents.url))
        ]

        for vector in vectors {
            XCTAssertFalse(vector.url.isFileURL, "Precondition failed for \(vector.name): expected non-file URL")
            XCTAssertNil(
                EnclosingHost.hostAppURL(forExtensionBundleAt: vector.url),
                "Expected \(vector.name) to be rejected"
            )
        }
    }

    func testRejectsDotAndDotDotPathComponents() throws {
        let root = try makeTempDirectory(prefix: "EnclosingHostTraversal")
        let (_, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: KontextConstants.appBundleIdentifier
        )
        let subURL = root.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subURL, withIntermediateDirectories: true)

        let rootPath = root.path
        let extensionPath = extensionURL.path

        let encodedSubPath = try XCTUnwrap(subURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed))
        var encodedDotDotComponents = URLComponents()
        encodedDotDotComponents.scheme = "file"
        encodedDotDotComponents.percentEncodedPath = encodedSubPath
            + "/%2e%2e/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"

        let encodedPlugInsPath = try XCTUnwrap(
            root.appending(path: "Kontext.app/Contents/PlugIns", directoryHint: .isDirectory).path
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        )
        var encodedDotComponents = URLComponents()
        encodedDotComponents.scheme = "file"
        encodedDotComponents.percentEncodedPath = encodedPlugInsPath
            + "/%2e/KontextFinderSync.appex"

        let vectors: [(name: String, url: URL, forbiddenComponent: String, resolvesToExtension: Bool)] = [
            (
                "dot before app bundle",
                URL(fileURLWithPath: "\(rootPath)/./Kontext.app/Contents/PlugIns/KontextFinderSync.appex", isDirectory: true),
                ".",
                true
            ),
            (
                "dot before extension bundle",
                URL(fileURLWithPath: "\(rootPath)/Kontext.app/Contents/PlugIns/./KontextFinderSync.appex", isDirectory: true),
                ".",
                true
            ),
            (
                "trailing dot component",
                URL(fileURLWithPath: "\(extensionPath)/.", isDirectory: true),
                ".",
                true
            ),
            (
                "dot-dot before app bundle",
                URL(fileURLWithPath: "\(rootPath)/sub/../Kontext.app/Contents/PlugIns/KontextFinderSync.appex", isDirectory: true),
                "..",
                true
            ),
            (
                "dot-dot after extension bundle",
                URL(fileURLWithPath: "\(extensionPath)/../KontextFinderSync.appex", isDirectory: true),
                "..",
                true
            ),
            (
                "trailing dot-dot component",
                URL(fileURLWithPath: "\(extensionPath)/..", isDirectory: true),
                "..",
                false
            ),
            (
                "percent-encoded dot-dot component",
                try XCTUnwrap(encodedDotDotComponents.url),
                "..",
                true
            ),
            (
                "percent-encoded dot component",
                try XCTUnwrap(encodedDotComponents.url),
                ".",
                true
            )
        ]

        for vector in vectors {
            XCTAssertTrue(vector.url.isFileURL, "Precondition failed for \(vector.name): expected file URL")
            XCTAssertTrue(vector.url.path.hasPrefix("/"), "Precondition failed for \(vector.name): expected absolute path")
            XCTAssertTrue(
                vector.url.pathComponents.contains(vector.forbiddenComponent),
                "Precondition failed for \(vector.name): expected pathComponents to contain '\(vector.forbiddenComponent)', got \(vector.url.pathComponents)"
            )
            if vector.resolvesToExtension {
                XCTAssertEqual(
                    vector.url.standardizedFileURL.path,
                    extensionURL.path,
                    "Precondition failed for \(vector.name): expected path to resolve to real extension bundle"
                )
            }
            XCTAssertNil(
                EnclosingHost.hostAppURL(forExtensionBundleAt: vector.url),
                "Expected \(vector.name) to be rejected"
            )
        }
    }

    func testRejectsRelativeAndMalformedFileURLs() throws {
        let relativeURL = try XCTUnwrap(URL(string: "file:Kontext.app/Contents/PlugIns/KontextFinderSync.appex"))
        XCTAssertTrue(relativeURL.isFileURL)
        XCTAssertFalse(relativeURL.path.hasPrefix("/"))
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: relativeURL))

        let relativeTraversalURL = try XCTUnwrap(URL(string: "file:../Kontext.app/Contents/PlugIns/KontextFinderSync.appex"))
        XCTAssertTrue(relativeTraversalURL.isFileURL)
        XCTAssertFalse(relativeTraversalURL.path.hasPrefix("/"))
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: relativeTraversalURL))

        let hostOnlyURL = try XCTUnwrap(URL(string: "file://localhost"))
        XCTAssertTrue(hostOnlyURL.isFileURL)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: hostOnlyURL))

        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: rootURL))

        let root = try makeTempDirectory(prefix: "EnclosingHostMissing")
        let missingExtensionURL = root.appending(
            path: "Missing.app/Contents/PlugIns/KontextFinderSync.appex",
            directoryHint: .isDirectory
        )
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: missingExtensionURL))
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

    func testRejectsInvalidBundleNamesAndContentsDirectory() throws {
        let vectors: [(name: String, appName: String, contentsName: String, extensionName: String)] = [
            ("wrong Contents directory", "Kontext.app", "Resources", "KontextFinderSync.appex"),
            ("non-.app host bundle", "Kontext.bundle", "Contents", "KontextFinderSync.appex"),
            ("bare .app host name", ".app", "Contents", "KontextFinderSync.appex"),
            ("bare .appex extension name", "Kontext.app", "Contents", ".appex")
        ]

        for vector in vectors {
            let root = try makeTempDirectory(prefix: "EnclosingHostNames")
            let contentsURL = root
                .appending(path: vector.appName, directoryHint: .isDirectory)
                .appending(path: vector.contentsName, directoryHint: .isDirectory)
            let extensionURL = contentsURL
                .appending(path: "PlugIns", directoryHint: .isDirectory)
                .appending(path: vector.extensionName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: extensionURL, withIntermediateDirectories: true)
            try writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)

            XCTAssertNil(
                EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL),
                "Expected \(vector.name) to be rejected"
            )
        }
    }

    func testRejectsNonDirectoryBundleComponents() throws {
        let fileAsExtensionRoot = try makeTempDirectory(prefix: "EnclosingHostFileExt")
        let appContentsURL = fileAsExtensionRoot.appending(path: "Kontext.app/Contents", directoryHint: .isDirectory)
        let plugInsURL = appContentsURL.appending(path: "PlugIns", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plugInsURL, withIntermediateDirectories: true)
        try writeInfoPlist(in: appContentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)
        let fileExtensionURL = plugInsURL.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
        try Data("not-a-directory".utf8).write(to: fileExtensionURL)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: fileExtensionURL))

        let fileAsPlugInsRoot = try makeTempDirectory(prefix: "EnclosingHostFilePlugIns")
        let contentsURL = fileAsPlugInsRoot.appending(path: "Kontext.app/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        try writeInfoPlist(in: contentsURL, bundleIdentifier: KontextConstants.appBundleIdentifier)
        let filePlugInsURL = contentsURL.appending(path: "PlugIns", directoryHint: .notDirectory)
        try Data("not-a-directory".utf8).write(to: filePlugInsURL)
        let nestedURL = filePlugInsURL.appending(path: "KontextFinderSync.appex", directoryHint: .isDirectory)
        XCTAssertNil(EnclosingHost.hostAppURL(forExtensionBundleAt: nestedURL))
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

    func testRejectsInvalidInfoPlistVariants() throws {
        let nonStringIdentifierPlist = try encodePlist(["CFBundleIdentifier": 123])
        let missingIdentifierPlist = try encodePlist(["CFBundlePackageType": "APPL"])
        let arrayPlist = try PropertyListSerialization.data(
            fromPropertyList: [KontextConstants.appBundleIdentifier],
            format: .xml,
            options: 0
        )

        let fileVectors: [(name: String, data: Data)] = [
            ("empty plist", Data()),
            ("missing CFBundleIdentifier", missingIdentifierPlist),
            ("non-string CFBundleIdentifier", nonStringIdentifierPlist),
            ("array root plist", arrayPlist)
        ]

        for vector in fileVectors {
            let root = try makeTempDirectory(prefix: "EnclosingHostPlistVariant")
            let (appURL, extensionURL) = try makeHostBundle(
                in: root,
                appName: "Kontext.app",
                bundleIdentifier: nil
            )
            let infoPlistURL = appURL.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)
            try vector.data.write(to: infoPlistURL)

            XCTAssertNil(
                EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL),
                "Expected \(vector.name) to be rejected"
            )
        }

        let dirRoot = try makeTempDirectory(prefix: "EnclosingHostPlistDir")
        let (appURL, extensionURL) = try makeHostBundle(
            in: dirRoot,
            appName: "Kontext.app",
            bundleIdentifier: nil
        )
        let dirInfoPlistURL = appURL.appending(path: "Contents/Info.plist", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dirInfoPlistURL, withIntermediateDirectories: true)
        XCTAssertNil(
            EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL),
            "Expected directory Info.plist to be rejected"
        )
    }

    func testEnforcesMaxInfoPlistByteCount() throws {
        let maxInfoPlistByteCount = 1_048_576
        let basePlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": KontextConstants.appBundleIdentifier,
                "CFBundlePackageType": "APPL"
            ],
            format: .xml,
            options: 0
        )
        XCTAssertLessThan(basePlist.count, maxInfoPlistByteCount)

        let exactLimitPlist = basePlist + Data(repeating: 0x20, count: maxInfoPlistByteCount - basePlist.count)
        let oversizedPlist = exactLimitPlist + Data([0x20])

        XCTAssertEqual(exactLimitPlist.count, maxInfoPlistByteCount)
        XCTAssertEqual(oversizedPlist.count, maxInfoPlistByteCount + 1)

        let parsedOversized = try PropertyListSerialization.propertyList(
            from: oversizedPlist,
            options: [],
            format: nil
        ) as? [String: Any]
        XCTAssertEqual(parsedOversized?["CFBundleIdentifier"] as? String, KontextConstants.appBundleIdentifier)

        let root = try makeTempDirectory(prefix: "EnclosingHostPlistSizeLimit")
        let (appURL, extensionURL) = try makeHostBundle(
            in: root,
            appName: "Kontext.app",
            bundleIdentifier: nil
        )
        let infoPlistURL = appURL.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)

        try exactLimitPlist.write(to: infoPlistURL)
        let resolvedAtLimit = EnclosingHost.hostAppURL(forExtensionBundleAt: extensionURL)
        XCTAssertEqual(resolvedAtLimit?.isFileURL, true)
        XCTAssertEqual(resolvedAtLimit?.path, appURL.path)

        try oversizedPlist.write(to: infoPlistURL)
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
