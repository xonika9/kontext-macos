import Foundation
import XCTest
@testable import KontextCore

final class LocalizationParityTests: XCTestCase {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private var hostResources: URL {
        Self.repositoryRoot.appendingPathComponent("Sources/Kontext/Resources", isDirectory: true)
    }

    private var extensionResources: URL {
        Self.repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/Resources", isDirectory: true)
    }

    func testHostLocalizationsHaveIdenticalNonEmptyKeys() {
        assertParity(in: hostResources)
    }

    func testExtensionLocalizationsHaveIdenticalNonEmptyKeys() {
        assertParity(in: extensionResources)
    }

    func testEveryRegisteredActionIsLocalizedInHostAndExtension() {
        let hostTables = tables(in: hostResources)
        let extensionTables = tables(in: extensionResources)

        for descriptor in KontextAction.defaultDescriptors {
            assertKey(descriptor.localizationKey, existsIn: hostTables, location: "Host")
            assertKey(descriptor.localizationKey, existsIn: extensionTables, location: "Extension")
        }
    }

    func testBuiltInTemplateTitlesAreLocalizedInExtension() {
        let extensionTables = tables(in: extensionResources)

        for template in FileTemplateCatalog.builtInTemplates {
            let key = try? XCTUnwrap(template.localizationKey)
            guard let key else {
                XCTFail("Built-in template \(template.id) is missing a localization key")
                continue
            }
            assertKey(key, existsIn: extensionTables, location: "Extension")
        }
    }

    // MARK: - Helpers

    private func assertParity(
        in resources: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let russian = loadStrings(from: resources.appendingPathComponent("ru.lproj/Localizable.strings"), file: file, line: line)
        let english = loadStrings(from: resources.appendingPathComponent("en.lproj/Localizable.strings"), file: file, line: line)

        XCTAssertFalse(russian.isEmpty, "Russian strings are empty in \(resources.path)", file: file, line: line)
        XCTAssertFalse(english.isEmpty, "English strings are empty in \(resources.path)", file: file, line: line)

        let russianKeys = Set(russian.keys)
        let englishKeys = Set(english.keys)
        XCTAssertEqual(
            russianKeys.subtracting(englishKeys),
            [],
            "Keys missing from English in \(resources.path)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            englishKeys.subtracting(russianKeys),
            [],
            "Keys missing from Russian in \(resources.path)",
            file: file,
            line: line
        )

        for (language, table) in [("ru", russian), ("en", english)] {
            for (key, value) in table {
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty \(language) translation for \(key) in \(resources.path)",
                    file: file,
                    line: line
                )
            }
        }
    }

    private func tables(in resources: URL) -> [String: [String: String]] {
        [
            "ru": loadStrings(from: resources.appendingPathComponent("ru.lproj/Localizable.strings")),
            "en": loadStrings(from: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        ]
    }

    private func assertKey(
        _ key: String,
        existsIn tables: [String: [String: String]],
        location: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for language in ["ru", "en"] {
            let value = tables[language]?[key]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(
                value.isEmpty,
                "Missing \(language) localization for \(key) in \(location)",
                file: file,
                line: line
            )
        }
    }

    private func loadStrings(
        from url: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> [String: String] {
        guard let dictionary = NSDictionary(contentsOf: url) else {
            XCTFail("Unable to read strings file at \(url.path)", file: file, line: line)
            return [:]
        }
        var result: [String: String] = [:]
        for (key, value) in dictionary {
            if let key = key as? String, let value = value as? String {
                result[key] = value
            }
        }
        return result
    }
}
