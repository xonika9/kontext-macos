import Foundation
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class AppDelegateIncomingURLTests: XCTestCase {
    func testIncomingURLSurfacesDistinctSafeErrorsAndClearsOnSuccess() async throws {
        let root = try makeTempDirectory(prefix: "kontext-incoming-url")
        let tokenStore = IPCTokenStore(fileURL: root.appendingPathComponent("ipc.token"))
        let token = try tokenStore.ensureToken()

        let secretFolderName = "SECRET_FOLDER_MARKER_9911"
        let destination = root.appendingPathComponent(secretFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let readOnlyFolderName = "SECRET_READONLY_MARKER_4422"
        let readOnlyDestination = root.appendingPathComponent(readOnlyFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDestination, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDestination.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDestination.path)
        }

        let secretTemplateName = "SECRET_TEMPLATE_MARKER_7733"
        let secretLaunchDetail = "SECRET_LAUNCH_DETAIL_8844"

        let launcher = FakeAppLauncher(error: NSError(
            domain: "TestLauncher", code: 1, userInfo: [NSLocalizedDescriptionKey: secretLaunchDetail]
        ))
        let executor = ActionExecutor(
            vsCodeLocator: FakeVSCodeLocator(
                url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app", isDirectory: true)
            ),
            launcher: launcher,
            fileRevealer: FakeFileRevealer(),
            templatesDirectoryURL: root.appendingPathComponent("Templates", isDirectory: true)
        )
        let delegate = try makeIsolatedAppDelegate(root: root, tokenStore: tokenStore, executor: executor)
        XCTAssertNil(delegate.settings.actionErrorMessage)

        let launchURL = try ActionURLCodec.encode(
            KontextCommand(action: .openInVSCode, targets: [destination], token: token)
        )
        await delegate.handleIncomingURL(launchURL)?.value
        let launchMessage = try XCTUnwrap(delegate.settings.actionErrorMessage)
        assertSafe(
            launchMessage,
            forbidden: [secretFolderName, destination.path, secretLaunchDetail, token]
        )

        let missingTemplateURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destination],
                templateID: secretTemplateName,
                token: token
            )
        )
        await delegate.handleIncomingURL(missingTemplateURL)?.value
        let templateMessage = try XCTUnwrap(delegate.settings.actionErrorMessage)
        assertSafe(
            templateMessage,
            forbidden: [secretFolderName, destination.path, secretTemplateName, token]
        )

        let writeFailURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [readOnlyDestination],
                templateID: "txt",
                token: token
            )
        )
        await delegate.handleIncomingURL(writeFailURL)?.value
        let writeMessage = try XCTUnwrap(delegate.settings.actionErrorMessage)
        assertSafe(
            writeMessage,
            forbidden: [readOnlyFolderName, readOnlyDestination.path, token]
        )

        XCTAssertEqual(
            Set([launchMessage, templateMessage, writeMessage]).count,
            3,
            "Editor launch failure, missing template, and write failure must surface distinct messages"
        )

        let successURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destination],
                templateID: "txt",
                token: token
            )
        )
        await delegate.handleIncomingURL(successURL)?.value
        XCTAssertNil(delegate.settings.actionErrorMessage)
    }

    func testIncomingURLRejectionsAndCopyPathLeaveActionErrorUntouched() async throws {
        let root = try makeTempDirectory(prefix: "kontext-incoming-ignore")
        let tokenStore = IPCTokenStore(fileURL: root.appendingPathComponent("ipc.token"))
        let token = try tokenStore.ensureToken()
        let destination = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let executor = ActionExecutor(
            vsCodeLocator: FakeVSCodeLocator(url: nil),
            launcher: FakeAppLauncher(),
            fileRevealer: FakeFileRevealer(),
            templatesDirectoryURL: root.appendingPathComponent("Templates", isDirectory: true)
        )
        let delegate = try makeIsolatedAppDelegate(root: root, tokenStore: tokenStore, executor: executor)

        let badTokenURL = try ActionURLCodec.encode(
            KontextCommand(action: .openInVSCode, targets: [destination], token: String(repeating: "0", count: 64))
        )
        let multiTargetNewFileURL = try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destination, root.appendingPathComponent("Extra")],
                templateID: "txt",
                token: token
            )
        )
        let copyPathURL = try ActionURLCodec.encode(
            KontextCommand(action: .copyPath, targets: [destination], token: token)
        )

        XCTAssertNil(delegate.handleIncomingURL(badTokenURL))
        XCTAssertNil(delegate.settings.actionErrorMessage)

        await delegate.handleIncomingURL(multiTargetNewFileURL)?.value
        XCTAssertNil(delegate.settings.actionErrorMessage)

        await delegate.handleIncomingURL(copyPathURL)?.value
        XCTAssertNil(delegate.settings.actionErrorMessage)

        let vsCodeMissingURL = try ActionURLCodec.encode(
            KontextCommand(action: .openInVSCode, targets: [destination], token: token)
        )
        await delegate.handleIncomingURL(vsCodeMissingURL)?.value
        let existingError = try XCTUnwrap(delegate.settings.actionErrorMessage)

        XCTAssertNil(delegate.handleIncomingURL(badTokenURL))
        XCTAssertEqual(delegate.settings.actionErrorMessage, existingError)

        await delegate.handleIncomingURL(multiTargetNewFileURL)?.value
        XCTAssertEqual(delegate.settings.actionErrorMessage, existingError)

        await delegate.handleIncomingURL(copyPathURL)?.value
        XCTAssertEqual(delegate.settings.actionErrorMessage, existingError)
    }

    private func assertSafe(
        _ message: String,
        forbidden: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file: file, line: line)
        for fragment in forbidden {
            XCTAssertFalse(
                message.contains(fragment),
                "Action error message must not leak sensitive detail '\(fragment)': \(message)",
                file: file,
                line: line
            )
        }
    }
}
