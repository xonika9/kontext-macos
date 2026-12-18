import Foundation
import XCTest
@testable import KontextCore

final class ActionURLCodecTests: XCTestCase {
    private let token = String(repeating: "a1b2c3d4", count: 8)

    func testRoundTripOpenInVSCodeWithUnicodeSpacesQuotesAndMultipleTargets() throws {
        let targets = [
            URL(fileURLWithPath: "/Users/example/Documents/Мои документы/отчёт \"финал\".pdf"),
            URL(fileURLWithPath: "/Users/example/Documents/projects/agent-skills/README.md"),
            URL(fileURLWithPath: "/Users/example/Desktop/space folder/quote's file.txt")
        ]
        let command = KontextCommand(
            action: .openInVSCode,
            targets: targets,
            templateID: nil,
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        XCTAssertEqual(url.scheme, "kontext")
        XCTAssertEqual(url.host, "run")
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes)

        let decoded = try ActionURLCodec.decode(url, expectedToken: token)
        XCTAssertEqual(decoded.action, .openInVSCode)
        XCTAssertEqual(decoded.targets.map(\.path), targets.map(\.path))
        XCTAssertNil(decoded.templateID)
        XCTAssertEqual(decoded.token, token)
        XCTAssertEqual(decoded, command)
    }

    func testRoundTripWithOneThousandTargetsWithinLimit() throws {
        let targets = (0..<1000).map { index in
            URL(fileURLWithPath: "/tmp/kontext-tests/dir-\(index % 10)/file \(index)-отчёт.txt")
        }
        let command = KontextCommand(
            action: .openInVSCode,
            targets: targets,
            templateID: nil,
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        let byteCount = url.absoluteString.utf8.count
        XCTAssertLessThanOrEqual(byteCount, ActionURLCodec.maxEncodedURLBytes)
        XCTAssertGreaterThan(byteCount, 1000)

        let decoded = try ActionURLCodec.decode(url, expectedToken: token)
        XCTAssertEqual(decoded.action, .openInVSCode)
        XCTAssertEqual(decoded.targets.count, 1000)
        XCTAssertEqual(decoded.targets.map(\.path), targets.map(\.path))
        XCTAssertEqual(decoded.templateID, nil)
        XCTAssertEqual(decoded.token, token)
    }

    func testRoundTripCreateFileWithBuiltInTemplate() throws {
        let target = URL(fileURLWithPath: "/Users/example/Documents/projects/kontext-macos", isDirectory: true)
        let command = KontextCommand(
            action: .createFile,
            targets: [target],
            templateID: "md",
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)

        XCTAssertEqual(decoded.action, .createFile)
        XCTAssertEqual(decoded.targets.map(\.path), [target.path])
        XCTAssertEqual(decoded.templateID, "md")
        XCTAssertEqual(decoded.token, token)
    }

    func testRoundTripCreateFileWithCustomTemplateIdentifier() throws {
        let target = URL(fileURLWithPath: "/Users/example/Documents/Мои документы", isDirectory: true)
        let templateID = "Встреча — заметки.md"
        let command = KontextCommand(
            action: .createFile,
            targets: [target],
            templateID: templateID,
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)

        XCTAssertEqual(decoded.action, .createFile)
        XCTAssertEqual(decoded.targets.map(\.path), [target.path])
        XCTAssertEqual(decoded.templateID, templateID)
        XCTAssertEqual(decoded.token, token)
    }

    func testRoundTripCopyPathWithoutTemplate() throws {
        let target = URL(fileURLWithPath: "/Users/example/Documents/projects", isDirectory: true)
        let command = KontextCommand(action: .copyPath, targets: [target], templateID: nil, token: token)

        let url = try ActionURLCodec.encode(command)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)

        XCTAssertEqual(decoded.action, .copyPath)
        XCTAssertEqual(decoded.targets.map(\.path), [target.path])
        XCTAssertNil(decoded.templateID)
        XCTAssertEqual(decoded.token, token)
    }

    func testRejectsWrongScheme() {
        let url = makeURL(scheme: "https", action: "copyPath", token: token, targets: ["/tmp"])

        XCTAssertThrowsError(try ActionURLCodec.decode(url)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidScheme)
        }
    }

    func testRejectsWrongHost() {
        let url = makeURL(host: "other", action: "copyPath", token: token, targets: ["/tmp"])

        XCTAssertThrowsError(try ActionURLCodec.decode(url)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidHost)
        }
    }

    func testRejectsUnknownAndMissingActionID() {
        let unknownURL = makeURL(action: "runShell", token: token, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(unknownURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidAction)
        }

        let missingActionURL = makeURL(action: nil, token: token, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(missingActionURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidAction)
        }
    }

    func testRejectsMissingWrongAndEmptyToken() {
        let missingTokenURL = makeURL(action: "copyPath", token: nil, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(missingTokenURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .missingToken)
        }
        XCTAssertThrowsError(try ActionURLCodec.decode(missingTokenURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .missingToken)
        }

        let emptyTokenURL = makeURL(action: "copyPath", token: "", targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(emptyTokenURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .missingToken)
        }

        let validURL = makeURL(action: "copyPath", token: token, targets: ["/tmp"])
        let wrongToken = String(repeating: "f", count: 64)
        XCTAssertThrowsError(try ActionURLCodec.decode(validURL, expectedToken: wrongToken)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .tokenMismatch)
        }
        XCTAssertThrowsError(try ActionURLCodec.decode(validURL, expectedToken: "")) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .tokenMismatch)
        }

        let otherTokenURL = makeURL(action: "copyPath", token: wrongToken, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(otherTokenURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .tokenMismatch)
        }
    }

    func testRejectsMissingTargets() {
        let url = makeURL(action: "openInVSCode", token: token, targets: [])
        XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .missingTargets)
        }

        XCTAssertThrowsError(
            try ActionURLCodec.encode(KontextCommand(action: .openInVSCode, targets: [], token: token))
        ) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .missingTargets)
        }
    }

    func testRejectsRelativePaths() {
        let url = makeURL(action: "openInVSCode", token: token, targets: ["relative/path.txt"])
        XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTarget)
        }

        XCTAssertThrowsError(
            try ActionURLCodec.encode(
                KontextCommand(action: .openInVSCode, targets: [URL(string: "relative/path.txt")!], token: token)
            )
        )
    }

    func testRejectsDotDotTraversal() {
        let traversal = "/Users/example/Documents/../../etc/passwd"
        let url = makeURL(action: "openInVSCode", token: token, targets: [traversal])
        XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .pathTraversal)
        }

        let rawTraversalURL = makeURL(action: "openInVSCode", token: token, targets: ["/tmp/.."])
        XCTAssertThrowsError(try ActionURLCodec.decode(rawTraversalURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .pathTraversal)
        }
    }

    func testRejectsURLsExceeding256KB() throws {
        let hugePath = "/" + String(repeating: "a", count: ActionURLCodec.maxEncodedURLBytes + 1024)
        let hugeURL = URL(fileURLWithPath: hugePath)

        XCTAssertThrowsError(
            try ActionURLCodec.encode(KontextCommand(action: .openInVSCode, targets: [hugeURL], token: token))
        ) { error in
            guard case .urlTooLarge(let byteCount) = error as? ActionURLCodecError else {
                return XCTFail("Expected urlTooLarge, got \(error)")
            }
            XCTAssertGreaterThan(byteCount, ActionURLCodec.maxEncodedURLBytes)
        }

        let oversizedURL = makeURL(action: "openInVSCode", token: token, targets: [hugePath])
        XCTAssertGreaterThan(oversizedURL.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes)

        XCTAssertThrowsError(try ActionURLCodec.decode(oversizedURL, expectedToken: token)) { error in
            guard case .urlTooLarge = error as? ActionURLCodecError else {
                return XCTFail("Expected urlTooLarge, got \(error)")
            }
        }
    }

    func testMaximumLimitBoundaryIsAcceptedWhenWithinLimit() throws {
        let base = "/tmp/" + String(repeating: "x", count: ActionURLCodec.maxEncodedURLBytes - 128)
        let command = KontextCommand(
            action: .copyPath,
            targets: [URL(fileURLWithPath: base)],
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)
        XCTAssertEqual(decoded.targets.first?.path, base)
    }

    func testErrorsExcludePrivateMarkersFromDescriptionsAndReflection() {
        let cases: [(URL, ActionURLCodecError, String)] = [
            (
                makeURL(scheme: "secret-scheme-marker", action: "copyPath", token: token, targets: ["/tmp"]),
                .invalidScheme,
                "secret-scheme-marker"
            ),
            (
                makeURL(host: "secret-host-marker", action: "copyPath", token: token, targets: ["/tmp"]),
                .invalidHost,
                "secret-host-marker"
            ),
            (
                makeURL(action: "secret-action-marker", token: token, targets: ["/tmp"]),
                .invalidAction,
                "secret-action-marker"
            ),
            (
                makeURL(action: "openInVSCode", token: token, targets: ["secret-relative-marker/file.txt"]),
                .invalidTarget,
                "secret-relative-marker"
            ),
            (
                makeURL(action: "openInVSCode", token: token, targets: ["/Users/secret-traversal-marker/../etc/passwd"]),
                .pathTraversal,
                "secret-traversal-marker"
            )
        ]

        for (url, expectedError, marker) in cases {
            XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
                XCTAssertEqual(error as? ActionURLCodecError, expectedError)
                assertErrorExcludesMarker(error, marker: marker)
                assertErrorExcludesMarker(error, marker: token)
            }
        }

        let secretTokenMarker = String(repeating: "deadbeef", count: 8)
        let wrongTokenURL = makeURL(action: "copyPath", token: secretTokenMarker, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(wrongTokenURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .tokenMismatch)
            assertErrorExcludesMarker(error, marker: secretTokenMarker)
            assertErrorExcludesMarker(error, marker: token)
        }

        let oversizedMarker = "secret-oversized-marker"
        let hugePath = "/Users/\(oversizedMarker)/" + String(repeating: "a", count: ActionURLCodec.maxEncodedURLBytes + 1024)
        let oversizedURL = makeURL(action: "openInVSCode", token: token, targets: [hugePath])
        XCTAssertThrowsError(try ActionURLCodec.decode(oversizedURL, expectedToken: token)) { error in
            guard case .urlTooLarge(let byteCount) = error as? ActionURLCodecError else {
                return XCTFail("Expected urlTooLarge, got \(error)")
            }
            XCTAssertGreaterThan(byteCount, ActionURLCodec.maxEncodedURLBytes)
            assertErrorExcludesMarker(error, marker: oversizedMarker)
            assertErrorExcludesMarker(error, marker: token)
        }
    }

    // MARK: - Helpers

    private func assertErrorExcludesMarker(
        _ error: Error,
        marker: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(String(describing: error).contains(marker), "String(describing:) leaked marker", file: file, line: line)
        XCTAssertFalse(String(reflecting: error).contains(marker), "String(reflecting:) leaked marker", file: file, line: line)
        XCTAssertFalse(error.localizedDescription.contains(marker), "localizedDescription leaked marker", file: file, line: line)
    }

    private func makeURL(
        scheme: String = "kontext",
        host: String = "run",
        action: String?,
        token: String?,
        targets: [String]
    ) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        var items: [URLQueryItem] = []
        if let action {
            items.append(URLQueryItem(name: "action", value: action))
        }
        if let token {
            items.append(URLQueryItem(name: "token", value: token))
        }
        for target in targets {
            items.append(URLQueryItem(name: "target", value: target))
        }
        components.queryItems = items
        return components.url!
    }
}
