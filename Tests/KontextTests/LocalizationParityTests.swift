import Foundation
import XCTest
@testable import KontextCore

final class LocalizationParityTests: XCTestCase {
    private var hostResources: URL {
        repositoryRoot.appendingPathComponent("Sources/Kontext/Resources", isDirectory: true)
    }

    private var extensionResources: URL {
        repositoryRoot.appendingPathComponent("Sources/KontextFinderSync/Resources", isDirectory: true)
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
            guard let key = template.localizationKey else {
                XCTFail("Built-in template \(template.id) is missing a localization key")
                continue
            }
            assertKey(key, existsIn: extensionTables, location: "Extension")
        }
    }

    /// The family addresses the user informally; see «Тексты» in DESIGN.md.
    func testRussianStringsAddressTheUserInformally() throws {
        let formal = try Regex(#"(?i)\b(вы|вас|вам|вами|ваш[а-я]*|[а-яё]+(йте|ите|ьте)(сь)?)\b"#)
        for url in [hostResources, extensionResources].map({ $0.appendingPathComponent("ru.lproj/Localizable.strings") }) {
            let contents = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(contents.matches(of: formal).map { String(contents[$0.range]) }, [], url.path)
        }
    }

    func testAllLiteralLocalizationKeysInSourcesExistInTables() throws {
        let hostTables = tables(in: hostResources)
        let extensionTables = tables(in: extensionResources)

        let hostKeys = try extractLiteralKeys(
            in: repositoryRoot.appendingPathComponent("Sources/Kontext", isDirectory: true),
            patterns: [
                #"\bappLocalized\(\s*"([^"]+)""#,
                #"\bKontextLocalization\.localized\(\s*"([^"]+)""#,
                #"\btext\(\s*"([^"]+)"\s*,"#
            ]
        )
        XCTAssertFalse(hostKeys.isEmpty, "Expected to discover host localization keys in Sources/Kontext")
        for key in hostKeys.sorted() {
            assertKey(key, existsIn: hostTables, location: "Host")
        }

        let extensionKeys = try extractLiteralKeys(
            in: repositoryRoot.appendingPathComponent("Sources/KontextFinderSync", isDirectory: true),
            patterns: [
                #"\blocalized\(\s*"([^"]+)""#,
                #"\bKontextLocalization\.localized\(\s*"([^"]+)""#
            ]
        )
        XCTAssertFalse(extensionKeys.isEmpty, "Expected to discover extension localization keys in Sources/KontextFinderSync")
        for key in extensionKeys.sorted() {
            assertKey(key, existsIn: extensionTables, location: "Extension")
        }
    }

    // MARK: - Helpers

    private func extractLiteralKeys(in directory: URL, patterns: [String]) throws -> Set<String> {
        let regexes = try patterns.map { try NSRegularExpression(pattern: $0) }
        var keys: Set<String> = []
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return keys
        }
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            for regex in regexes {
                for match in regex.matches(in: source, range: range) {
                    if let keyRange = Range(match.range(at: 1), in: source) {
                        keys.insert(String(source[keyRange]))
                    }
                }
            }
        }
        return keys
    }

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

        let formatViolations = FormatSpecifierValidator.validateParity(russian: russian, english: english)
        XCTAssertEqual(
            formatViolations,
            [],
            "Format specifier parity violations in \(resources.path): \(formatViolations.joined(separator: "; "))",
            file: file,
            line: line
        )
    }

    func testRawStringsScannerDetectsDuplicateKeysAndHandlesCommentsAndEscapes() throws {
        let validSource = """
        // "dup.key" = "commented line";
        /*
         "dup.key" = "commented block";
         */
        "dup.key" = "value with /* not a comment */ and // not a comment";
        "escaped\\"key" = "quote \\"here\\" and backslash \\\\";
        unquoted.key = "ok";
        """
        let validParsed = try StringsFileScanner.parse(validSource)
        XCTAssertEqual(validParsed.duplicateKeys, [])
        XCTAssertEqual(validParsed.entries["dup.key"], "value with /* not a comment */ and // not a comment")
        XCTAssertEqual(validParsed.entries["escaped\"key"], "quote \"here\" and backslash \\")
        XCTAssertEqual(validParsed.entries["unquoted.key"], "ok")

        let duplicateSource = """
        "alpha" = "First";
        "beta" = "Second";
        "alpha" = "Duplicate";
        """
        let duplicateParsed = try StringsFileScanner.parse(duplicateSource)
        XCTAssertEqual(duplicateParsed.duplicateKeys, ["alpha"])

        let escapedDuplicateSource = """
        "quoted\\"key" = "First";
        "quoted\\"key" = "Second";
        """
        let escapedDuplicateParsed = try StringsFileScanner.parse(escapedDuplicateSource)
        XCTAssertEqual(escapedDuplicateParsed.duplicateKeys, ["quoted\"key"])
    }

    func testFormatSpecifierParityAcceptsValidSpecifiersReorderingAndEscapedPercent() {
        let english: [String: String] = [
            "reordered": "%1$d items in %2$@",
            "sequentialToPositional": "%d items in %@",
            "escapedPercent": "Progress: 100%% for %@",
            "numericTypes": "%u %ld %lld %.2f",
            "plain": "No placeholders here"
        ]
        let russian: [String: String] = [
            "reordered": "В %2$@ найдено %1$d",
            "sequentialToPositional": "В %2$@ найдено %1$d",
            "escapedPercent": "Готово на 100%% для %@",
            "numericTypes": "%u %ld %lld %f",
            "plain": "Без плейсхолдеров"
        ]

        XCTAssertEqual(
            FormatSpecifierValidator.validateParity(russian: russian, english: english),
            []
        )
    }

    func testFormatSpecifierParityRejectsMissingArgumentsTypeMismatchesAndMalformedSpecifiers() {
        let missingSecondArg = FormatSpecifierValidator.validateParity(
            russian: ["version": "Версия %@"],
            english: ["version": "Version %@ (%@)"]
        )
        XCTAssertEqual(missingSecondArg.count, 1)

        let mismatchedType = FormatSpecifierValidator.validateParity(
            russian: ["count": "Файлов: %@"],
            english: ["count": "Files: %d"]
        )
        XCTAssertEqual(mismatchedType.count, 1)

        let mismatchedLength = FormatSpecifierValidator.validateParity(
            russian: ["bytes": "%d байт"],
            english: ["bytes": "%lld bytes"]
        )
        XCTAssertEqual(mismatchedLength.count, 1)

        let malformedBothDangling = FormatSpecifierValidator.validateParity(
            russian: ["dangling": "Прогресс 50%"],
            english: ["dangling": "Progress 50%"]
        )
        XCTAssertEqual(malformedBothDangling.count, 2)

        let malformedBothUnknown = FormatSpecifierValidator.validateParity(
            russian: ["unknown": "Значение %q"],
            english: ["unknown": "Value %q"]
        )
        XCTAssertEqual(malformedBothUnknown.count, 2)

        let malformedBothZeroPosition = FormatSpecifierValidator.validateParity(
            russian: ["zero": "%0$@"],
            english: ["zero": "%0$@"]
        )
        XCTAssertEqual(malformedBothZeroPosition.count, 2)

        let malformedMixed = FormatSpecifierValidator.validateParity(
            russian: ["mixed": "%1$@ и %@"],
            english: ["mixed": "%1$@ and %2$@"]
        )
        XCTAssertEqual(malformedMixed.count, 1)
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
        let rawContents: String
        do {
            rawContents = try String(contentsOf: url, encoding: .utf8)
        } catch {
            XCTFail("Unable to read UTF-8 strings file at \(url.path): \(error)", file: file, line: line)
            return [:]
        }

        let parsed: StringsFileScanner.ParsedTable
        do {
            parsed = try StringsFileScanner.parse(rawContents)
        } catch {
            XCTFail("Unable to parse strings file at \(url.path): \(error)", file: file, line: line)
            return [:]
        }

        XCTAssertEqual(
            parsed.duplicateKeys,
            [],
            "Duplicate keys in \(url.path): \(parsed.duplicateKeys.joined(separator: ", "))",
            file: file,
            line: line
        )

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
        XCTAssertEqual(
            Set(parsed.entries.keys),
            Set(result.keys),
            "Raw scanner keys diverged from Foundation parser in \(url.path)",
            file: file,
            line: line
        )
        return result
    }
}

private enum StringsFileScanner {
    struct ParsedTable: Equatable {
        let entries: [String: String]
        let duplicateKeys: [String]
    }

    enum ParseError: Error, Equatable, CustomStringConvertible {
        case unterminatedComment
        case unterminatedString
        case unexpectedCharacter(String)
        case expectedEqualsOrSemicolon
        case expectedSemicolon

        var description: String {
            switch self {
            case .unterminatedComment:
                return "Unterminated block comment"
            case .unterminatedString:
                return "Unterminated quoted string"
            case let .unexpectedCharacter(char):
                return "Unexpected character '\(char)'"
            case .expectedEqualsOrSemicolon:
                return "Expected '=' or ';' after key"
            case .expectedSemicolon:
                return "Expected ';' after value"
            }
        }
    }

    static func parse(_ source: String) throws -> ParsedTable {
        let scalars = source.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex

        if index < end, scalars[index] == "\u{FEFF}" {
            index = scalars.index(after: index)
        }

        var entries: [String: String] = [:]
        var seenKeys: Set<String> = []
        var duplicateKeys: [String] = []

        func advance() {
            index = scalars.index(after: index)
        }

        func consume(_ prefix: String) -> Bool {
            guard scalars[index...].starts(with: prefix.unicodeScalars) else {
                return false
            }
            index = scalars.index(index, offsetBy: prefix.unicodeScalars.count)
            return true
        }

        func skipTrivia() throws {
            while index < end {
                if scalars[index].properties.isWhitespace {
                    advance()
                } else if consume("//") {
                    while index < end, scalars[index] != "\n", scalars[index] != "\r" {
                        advance()
                    }
                } else if consume("/*") {
                    while !consume("*/") {
                        guard index < end else {
                            throw ParseError.unterminatedComment
                        }
                        advance()
                    }
                } else {
                    return
                }
            }
        }

        func consumeDigits(upTo limit: Int, where isDigit: (UnicodeScalar) -> Bool) -> String {
            var digits = ""
            while digits.count < limit, index < end, isDigit(scalars[index]) {
                digits.unicodeScalars.append(scalars[index])
                advance()
            }
            return digits
        }

        func parseEscape() throws -> String {
            guard index < end else {
                throw ParseError.unterminatedString
            }
            let escaped = scalars[index]
            if ("0"..."7").contains(escaped) {
                let octal = consumeDigits(upTo: 3) { ("0"..."7").contains($0) }
                return UInt32(octal, radix: 8).flatMap(UnicodeScalar.init).map { String($0) } ?? ""
            }
            advance()
            switch escaped {
            case "n":
                return "\n"
            case "r":
                return "\r"
            case "t":
                return "\t"
            case "U":
                let hex = consumeDigits(upTo: 4, where: isHexDigit)
                guard hex.count == 4, let unicode = UInt32(hex, radix: 16).flatMap(UnicodeScalar.init) else {
                    return "U" + hex
                }
                return String(unicode)
            default:
                return String(escaped)
            }
        }

        func parseQuotedString() throws -> String {
            advance()
            var output = ""
            while index < end {
                let scalar = scalars[index]
                advance()
                switch scalar {
                case "\"":
                    return output
                case "\\":
                    output += try parseEscape()
                default:
                    output.unicodeScalars.append(scalar)
                }
            }
            throw ParseError.unterminatedString
        }

        func parseStringToken() throws -> String {
            guard index < end else {
                throw ParseError.unterminatedString
            }
            if scalars[index] == "\"" {
                return try parseQuotedString()
            }
            let start = index
            while index < end, isUnquotedTokenScalar(scalars[index]) {
                index = scalars.index(after: index)
            }
            if index == start {
                throw ParseError.unexpectedCharacter(String(scalars[index]))
            }
            return String(scalars[start..<index])
        }

        while true {
            try skipTrivia()
            if index >= end {
                break
            }

            let key = try parseStringToken()
            try skipTrivia()
            guard index < end else {
                throw ParseError.expectedEqualsOrSemicolon
            }

            let value: String
            if scalars[index] == ";" {
                index = scalars.index(after: index)
                value = key
            } else if scalars[index] == "=" {
                index = scalars.index(after: index)
                try skipTrivia()
                value = try parseStringToken()
                try skipTrivia()
                guard index < end, scalars[index] == ";" else {
                    throw ParseError.expectedSemicolon
                }
                index = scalars.index(after: index)
            } else {
                throw ParseError.expectedEqualsOrSemicolon
            }

            if !seenKeys.insert(key).inserted, !duplicateKeys.contains(key) {
                duplicateKeys.append(key)
            }
            entries[key] = value
        }

        return ParsedTable(entries: entries, duplicateKeys: duplicateKeys)
    }

    private static func isHexDigit(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "0" && scalar <= "9")
            || (scalar >= "a" && scalar <= "f")
            || (scalar >= "A" && scalar <= "F")
    }

    private static func isUnquotedTokenScalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z")
            || (scalar >= "a" && scalar <= "z")
            || (scalar >= "0" && scalar <= "9")
            || scalar == "_" || scalar == "." || scalar == "$"
            || scalar == ":" || scalar == "/" || scalar == "-"
    }
}

private enum FormatSpecifierValidator {
    enum ValidationError: Error, Equatable, CustomStringConvertible {
        case malformedSpecifier(String)
        case mixedPositionalAndSequential
        case conflictingTypesForPosition(Int, String, String)
        case missingPositionalIndex(Int)

        var description: String {
            switch self {
            case let .malformedSpecifier(fragment):
                return "Malformed format specifier '\(fragment)'"
            case .mixedPositionalAndSequential:
                return "Mixed positional and non-positional format specifiers"
            case let .conflictingTypesForPosition(position, first, second):
                return "Conflicting types for argument \(position): '\(first)' vs '\(second)'"
            case let .missingPositionalIndex(position):
                return "Missing positional argument index \(position)"
            }
        }
    }

    static func validateParity(russian: [String: String], english: [String: String]) -> [String] {
        var violations: [String] = []
        let keys = Set(russian.keys).union(english.keys).sorted()

        for key in keys {
            var russianSpecifiers: [String]?
            var englishSpecifiers: [String]?

            if let russianValue = russian[key] {
                do {
                    russianSpecifiers = try extractSpecifiers(from: russianValue)
                } catch {
                    violations.append("[\(key)] invalid ru format: \(error)")
                }
            }

            if let englishValue = english[key] {
                do {
                    englishSpecifiers = try extractSpecifiers(from: englishValue)
                } catch {
                    violations.append("[\(key)] invalid en format: \(error)")
                }
            }

            if let russianSpecifiers, let englishSpecifiers, russianSpecifiers != englishSpecifiers {
                violations.append("[\(key)] format mismatch ru=\(russianSpecifiers) en=\(englishSpecifiers)")
            }
        }

        return violations
    }

    static func extractSpecifiers(from format: String) throws -> [String] {
        let scalars = format.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex

        var byPosition: [Int: String] = [:]
        var nextSequential = 1
        var sawPositional = false
        var sawSequential = false

        func record(position: Int?, type: String) throws {
            let resolvedPosition: Int
            if let position {
                sawPositional = true
                resolvedPosition = position
            } else {
                sawSequential = true
                resolvedPosition = nextSequential
                nextSequential += 1
            }

            if sawPositional && sawSequential {
                throw ValidationError.mixedPositionalAndSequential
            }

            if let existing = byPosition[resolvedPosition], existing != type {
                throw ValidationError.conflictingTypesForPosition(resolvedPosition, existing, type)
            }
            byPosition[resolvedPosition] = type
        }

        func consumePositionalIndex(specStart: String.UnicodeScalarView.Index) throws -> Int? {
            let saved = index
            var digits = ""
            while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                digits.unicodeScalars.append(scalars[index])
                index = scalars.index(after: index)
            }
            if !digits.isEmpty, index < end, scalars[index] == "$" {
                index = scalars.index(after: index)
                guard let position = Int(digits), position > 0 else {
                    throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
                }
                return position
            }
            index = saved
            return nil
        }

        while index < end {
            guard scalars[index] == "%" else {
                index = scalars.index(after: index)
                continue
            }

            let specStart = index
            index = scalars.index(after: index)
            guard index < end else {
                throw ValidationError.malformedSpecifier("%")
            }

            if scalars[index] == "%" {
                index = scalars.index(after: index)
                continue
            }

            let explicitPosition = try consumePositionalIndex(specStart: specStart)

            while index < end, isFlag(scalars[index]) {
                index = scalars.index(after: index)
            }

            if index < end, scalars[index] == "*" {
                index = scalars.index(after: index)
                let widthPosition = try consumePositionalIndex(specStart: specStart)
                try record(position: widthPosition, type: "d")
            } else {
                while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                    index = scalars.index(after: index)
                }
            }

            if index < end, scalars[index] == "." {
                index = scalars.index(after: index)
                if index < end, scalars[index] == "*" {
                    index = scalars.index(after: index)
                    let precisionPosition = try consumePositionalIndex(specStart: specStart)
                    try record(position: precisionPosition, type: "d")
                } else {
                    while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                        index = scalars.index(after: index)
                    }
                }
            }

            let length = consumeLengthModifier(in: scalars, index: &index)

            guard index < end else {
                throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
            }
            let conversion = scalars[index]
            index = scalars.index(after: index)

            guard let canonicalType = canonicalSpecifierType(length: length, conversion: conversion) else {
                throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
            }

            try record(position: explicitPosition, type: canonicalType)
        }

        guard let maxPosition = byPosition.keys.max() else {
            return []
        }

        var ordered: [String] = []
        ordered.reserveCapacity(maxPosition)
        for position in 1...maxPosition {
            guard let type = byPosition[position] else {
                throw ValidationError.missingPositionalIndex(position)
            }
            ordered.append(type)
        }
        return ordered
    }

    private static func isFlag(_ scalar: UnicodeScalar) -> Bool {
        scalar == "-" || scalar == "+" || scalar == " " || scalar == "#" || scalar == "0" || scalar == "'"
    }

    private static func consumeLengthModifier(
        in scalars: String.UnicodeScalarView,
        index: inout String.UnicodeScalarView.Index
    ) -> String {
        let end = scalars.endIndex
        guard index < end else { return "" }
        let first = scalars[index]
        let next = scalars.index(after: index)

        if (first == "h" || first == "l"), next < end, scalars[next] == first {
            index = scalars.index(after: next)
            return first == "h" ? "hh" : "ll"
        }

        switch first {
        case "h", "l", "q", "L", "z", "t", "j":
            index = next
            return String(first)
        default:
            return ""
        }
    }

    private static func canonicalSpecifierType(length: String, conversion: UnicodeScalar) -> String? {
        let integerLengths: Set<String> = ["", "hh", "h", "l", "ll", "q", "z", "t", "j"]
        let normalizedIntegerLength = length == "q" ? "ll" : length

        switch conversion {
        case "@":
            return length.isEmpty ? "@" : nil
        case "d", "i":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)d" : nil
        case "D":
            return length.isEmpty ? "ld" : nil
        case "u":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)u" : nil
        case "U":
            return length.isEmpty ? "lu" : nil
        case "o":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)o" : nil
        case "O":
            return length.isEmpty ? "lo" : nil
        case "x", "X":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)x" : nil
        case "f", "F", "e", "E", "g", "G", "a", "A":
            guard length.isEmpty || length == "l" || length == "L" else { return nil }
            let normalizedFloatLength = length == "l" ? "" : length
            return "\(normalizedFloatLength)f"
        case "c":
            return (length.isEmpty || length == "l") ? "\(length)c" : nil
        case "C":
            return length.isEmpty ? "lc" : nil
        case "s":
            return (length.isEmpty || length == "l") ? "\(length)s" : nil
        case "S":
            return length.isEmpty ? "ls" : nil
        case "p":
            return length.isEmpty ? "p" : nil
        default:
            return nil
        }
    }
}
