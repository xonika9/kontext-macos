import Foundation
import XCTest
@testable import KontextCore

final class ActionURLCodecTests: XCTestCase {
    private let token = String(repeating: "a1b2c3d4", count: 8)

    func testRoundTripOpenInVSCodeWithUnicodeSpacesQuotesAndMultipleTargets() throws {
        let targets = [
            URL(fileURLWithPath: "/Users/xonika/Documents/Мои документы/отчёт \"финал\".pdf"),
            URL(fileURLWithPath: "/Users/xonika/Documents/projects/agent-skills/README.md"),
            URL(fileURLWithPath: "/Users/xonika/Desktop/space folder/quote's file.txt")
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
        let target = URL(fileURLWithPath: "/Users/xonika/Documents/projects/kontext-macos", isDirectory: true)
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
        let target = URL(fileURLWithPath: "/Users/xonika/Documents/Мои документы", isDirectory: true)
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
        let target = URL(fileURLWithPath: "/Users/xonika/Documents/projects", isDirectory: true)
        let command = KontextCommand(action: .copyPath, targets: [target], templateID: nil, token: token)

        let url = try ActionURLCodec.encode(command)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)

        XCTAssertEqual(decoded.action, .copyPath)
        XCTAssertEqual(decoded.targets.map(\.path), [target.path])
        XCTAssertNil(decoded.templateID)
        XCTAssertEqual(decoded.token, token)
    }

    func testRejectsWrongScheme() {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "run"
        components.queryItems = [
            URLQueryItem(name: "action", value: "copyPath"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "target", value: "/tmp")
        ]

        XCTAssertThrowsError(try ActionURLCodec.decode(components.url!)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidScheme("https"))
        }
    }

    func testRejectsWrongHost() {
        var components = URLComponents()
        components.scheme = "kontext"
        components.host = "other"
        components.queryItems = [
            URLQueryItem(name: "action", value: "copyPath"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "target", value: "/tmp")
        ]

        XCTAssertThrowsError(try ActionURLCodec.decode(components.url!)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidHost("other"))
        }
    }

    func testRejectsUnknownAndMissingActionID() {
        let unknownURL = makeURL(action: "runShell", token: token, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(unknownURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidAction("runShell"))
        }

        let missingActionURL = makeURL(action: nil, token: token, targets: ["/tmp"])
        XCTAssertThrowsError(try ActionURLCodec.decode(missingActionURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidAction(nil))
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
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTarget("relative/path.txt"))
        }

        XCTAssertThrowsError(
            try ActionURLCodec.encode(
                KontextCommand(action: .openInVSCode, targets: [URL(string: "relative/path.txt")!], token: token)
            )
        )
    }

    func testRejectsDotDotTraversal() {
        let traversal = "/Users/xonika/Documents/../../etc/passwd"
        let url = makeURL(action: "openInVSCode", token: token, targets: [traversal])
        XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .pathTraversal(traversal))
        }

        let rawTraversalURL = makeURL(action: "openInVSCode", token: token, targets: ["/tmp/.."])
        XCTAssertThrowsError(try ActionURLCodec.decode(rawTraversalURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .pathTraversal("/tmp/.."))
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

        var components = URLComponents()
        components.scheme = "kontext"
        components.host = "run"
        components.queryItems = [
            URLQueryItem(name: "action", value: "openInVSCode"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "target", value: hugePath)
        ]
        let oversizedURL = try XCTUnwrap(components.url)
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

    // MARK: - Helpers

    private func makeURL(action: String?, token: String?, targets: [String]) -> URL {
        var components = URLComponents()
        components.scheme = "kontext"
        components.host = "run"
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
