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
        let baseURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .copyPath,
                targets: [URL(fileURLWithPath: "/")],
                token: token
            )
        )
        let paddingCount = ActionURLCodec.maxEncodedURLBytes - baseURL.absoluteString.utf8.count
        let exactPath = "/" + String(repeating: "x", count: paddingCount)
        let command = KontextCommand(
            action: .copyPath,
            targets: [URL(fileURLWithPath: exactPath)],
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        XCTAssertEqual(url.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes)
        XCTAssertTrue(ActionURLCodec.isWithinSizeLimit(url))
        XCTAssertTrue(ActionURLCodec.isWithinSizeLimit(url.absoluteString))

        let decoded = try ActionURLCodec.decode(url, expectedToken: token)
        XCTAssertEqual(decoded.targets.first?.path, exactPath)
    }

    func testURLOneByteOverLimitIsRejectedByEncodeDecodeAndSizeCheck() throws {
        let baseURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .copyPath,
                targets: [URL(fileURLWithPath: "/")],
                token: token
            )
        )
        let overByOnePath = "/" + String(
            repeating: "x",
            count: ActionURLCodec.maxEncodedURLBytes - baseURL.absoluteString.utf8.count + 1
        )

        XCTAssertThrowsError(
            try ActionURLCodec.encode(
                KontextCommand(
                    action: .copyPath,
                    targets: [URL(fileURLWithPath: overByOnePath)],
                    token: token
                )
            )
        ) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .urlTooLarge(ActionURLCodec.maxEncodedURLBytes + 1))
        }

        let overByOneURL = makeURL(action: "copyPath", token: token, targets: [overByOnePath])
        XCTAssertEqual(overByOneURL.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes + 1)
        XCTAssertFalse(ActionURLCodec.isWithinSizeLimit(overByOneURL))
        XCTAssertFalse(ActionURLCodec.isWithinSizeLimit(overByOneURL.absoluteString))

        XCTAssertThrowsError(try ActionURLCodec.decode(overByOneURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .urlTooLarge(ActionURLCodec.maxEncodedURLBytes + 1))
        }
    }

    func testOversizedForeignSchemeURLThrowsSizeLimitErrorBeforeSchemeCheck() {
        let prefix = "https://example.com/"
        let oversizedForeignString = prefix + String(
            repeating: "a",
            count: ActionURLCodec.maxEncodedURLBytes - prefix.utf8.count + 1
        )
        let oversizedForeignURL = URL(string: oversizedForeignString)!
        XCTAssertEqual(oversizedForeignURL.absoluteString.utf8.count, ActionURLCodec.maxEncodedURLBytes + 1)

        XCTAssertThrowsError(try ActionURLCodec.decode(oversizedForeignURL)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .urlTooLarge(ActionURLCodec.maxEncodedURLBytes + 1))
        }
    }

    func testSizeLimitUsesUTF8ByteCountForMultiByteStrings() {
        // "ж" is 2 UTF-8 bytes.
        let exactMultiByte = String(repeating: "ж", count: ActionURLCodec.maxEncodedURLBytes / 2)
        XCTAssertEqual(exactMultiByte.utf8.count, ActionURLCodec.maxEncodedURLBytes)
        XCTAssertTrue(ActionURLCodec.isWithinSizeLimit(exactMultiByte))

        let overByOneByte = exactMultiByte + "a"
        XCTAssertEqual(overByOneByte.utf8.count, ActionURLCodec.maxEncodedURLBytes + 1)
        XCTAssertFalse(ActionURLCodec.isWithinSizeLimit(overByOneByte))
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

    func testRejectsDuplicateActionTokenAndTemplateParametersInAnyOrder() {
        let duplicateActionCases: [[URLQueryItem]] = [
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "action", value: "openInVSCode"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "openInVSCode"),
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "action", value: nil),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: nil),
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: ""),
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ]
        ]

        for items in duplicateActionCases {
            let url = makeRawURL(queryItems: items)
            XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
                XCTAssertEqual(error as? ActionURLCodecError, .duplicateParameter("action"))
            }
        }

        let otherToken = String(repeating: "f", count: 64)
        let duplicateTokenCases: [[URLQueryItem]] = [
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "token", value: otherToken),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: otherToken),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "token", value: nil),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: nil),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "copyPath"),
                URLQueryItem(name: "token", value: ""),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "target", value: "/tmp")
            ]
        ]

        for items in duplicateTokenCases {
            let url = makeRawURL(queryItems: items)
            XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
                XCTAssertEqual(error as? ActionURLCodecError, .duplicateParameter("token"))
            }
        }

        let duplicateTemplateCases: [[URLQueryItem]] = [
            [
                URLQueryItem(name: "action", value: "createFile"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "template", value: "md"),
                URLQueryItem(name: "template", value: "txt"),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "createFile"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "template", value: "txt"),
                URLQueryItem(name: "template", value: "md"),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "createFile"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "template", value: "md"),
                URLQueryItem(name: "template", value: nil),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "createFile"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "template", value: nil),
                URLQueryItem(name: "template", value: "md"),
                URLQueryItem(name: "target", value: "/tmp")
            ],
            [
                URLQueryItem(name: "action", value: "createFile"),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "template", value: ""),
                URLQueryItem(name: "template", value: "md"),
                URLQueryItem(name: "target", value: "/tmp")
            ]
        ]

        for items in duplicateTemplateCases {
            let url = makeRawURL(queryItems: items)
            XCTAssertThrowsError(try ActionURLCodec.decode(url, expectedToken: token)) { error in
                XCTAssertEqual(error as? ActionURLCodecError, .duplicateParameter("template"))
            }
        }
    }

    func testRejectsNulByteInTargetPathAndTemplateID() {
        let nulTargetURL = URL(string: "kontext://run?action=openInVSCode&token=\(token)&target=/tmp/file%00.txt")!
        XCTAssertThrowsError(try ActionURLCodec.decode(nulTargetURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTarget)
        }

        let nulTargetCommand = KontextCommand(
            action: .openInVSCode,
            targets: [URL(fileURLWithPath: "/tmp/file\0.txt")],
            token: token
        )
        XCTAssertThrowsError(try ActionURLCodec.encode(nulTargetCommand)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTarget)
        }

        let nulTemplateURL = URL(string: "kontext://run?action=createFile&token=\(token)&template=md%00evil&target=/tmp")!
        XCTAssertThrowsError(try ActionURLCodec.decode(nulTemplateURL, expectedToken: token)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTemplate)
        }

        let nulTemplateCommand = KontextCommand(
            action: .createFile,
            targets: [URL(fileURLWithPath: "/tmp")],
            templateID: "md\0evil",
            token: token
        )
        XCTAssertThrowsError(try ActionURLCodec.encode(nulTemplateCommand)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTemplate)
        }
    }

    func testRejectsNonFileTargetURLAtEncodeTime() {
        let remoteURL = URL(string: "https://example.com/tmp/file.txt")!
        let command = KontextCommand(
            action: .openInVSCode,
            targets: [remoteURL],
            token: token
        )

        XCTAssertThrowsError(try ActionURLCodec.encode(command)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .invalidTarget)
        }
    }

    func testRoundTripPreservesOrderAndSpecialCharactersInMultipleTargets() throws {
        let targets = [
            URL(fileURLWithPath: "/tmp/отчёт 100% + черновик & правки.md"),
            URL(fileURLWithPath: "/tmp/папка/a&b+c%20d — финал.txt")
        ]
        let command = KontextCommand(
            action: .openInVSCode,
            targets: targets,
            templateID: nil,
            token: token
        )

        let url = try ActionURLCodec.encode(command)
        let decoded = try ActionURLCodec.decode(url, expectedToken: token)

        XCTAssertEqual(decoded.targets.map(\.path), targets.map(\.path))
        XCTAssertEqual(decoded, command)
    }

    func testToleratesUnknownQueryKeysWhileStillRejectingInvalidToken() throws {
        let validURL = makeRawURL(queryItems: [
            URLQueryItem(name: "unknown", value: "1"),
            URLQueryItem(name: "action", value: "copyPath"),
            URLQueryItem(name: "extra", value: nil),
            URLQueryItem(name: "unknown", value: "2"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "target", value: "/tmp/first"),
            URLQueryItem(name: "target", value: "/tmp/second")
        ])

        let decoded = try ActionURLCodec.decode(validURL, expectedToken: token)
        XCTAssertEqual(decoded.action, .copyPath)
        XCTAssertEqual(decoded.targets.map(\.path), ["/tmp/first", "/tmp/second"])
        XCTAssertEqual(decoded.token, token)

        let wrongToken = String(repeating: "f", count: 64)
        XCTAssertThrowsError(try ActionURLCodec.decode(validURL, expectedToken: wrongToken)) { error in
            XCTAssertEqual(error as? ActionURLCodecError, .tokenMismatch)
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

    private func makeRawURL(
        scheme: String = "kontext",
        host: String = "run",
        queryItems: [URLQueryItem]
    ) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = queryItems
        return components.url!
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
