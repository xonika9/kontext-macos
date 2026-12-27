import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

@MainActor
final class SettingsViewModelTests: XCTestCase {
    /// Raw system errors may carry paths; Settings must replace them with a fixed safe message.
    private static let pathBearingError = StubError(
        message: "Operation failed at /tmp/synthetic-user/Library/LaunchAgents/dev.gotacat.Kontext.plist"
    )

    // MARK: - Actions

    func testTogglingActionPersistsConfigAndPostsReloadNotification() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertEqual(model.actions, KontextConfig.default.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)

        model.setEnabled(true, for: .createFile)

        XCTAssertTrue(model.isEnabled(.createFile))
        XCTAssertTrue(try fixture.configStore.load().actions.contains { $0.id == .createFile && $0.isEnabled })
        XCTAssertEqual(fixture.notifications.postCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.configURL.path))

        model.setEnabled(false, for: .createFile)

        XCTAssertFalse(model.isEnabled(.createFile))
        XCTAssertTrue(try fixture.configStore.load().actions.contains { $0.id == .createFile && !$0.isEnabled })
        XCTAssertEqual(fixture.notifications.postCount, 2)
        XCTAssertNil(model.configErrorMessage)
    }

    func testSettingSameEnabledStateDoesNotWriteOrNotify() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.setEnabled(true, for: .copyPath)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.configURL.path))
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertTrue(model.isEnabled(.copyPath))
    }

    func testReorderingActionsPersistsOrderWhileKeepingEnabledFlags() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        model.setEnabled(true, for: .createFile)
        XCTAssertEqual(fixture.notifications.postCount, 1)

        model.moveActionUp(.createFile)

        let expectedOrder: [ActionID] = [.copyPath, .createFile, .openInVSCode]
        XCTAssertEqual(model.actions.map(\.id), expectedOrder)
        XCTAssertEqual(model.actions.map(\.isEnabled), [true, true, true])
        let persisted = try fixture.configStore.load()
        XCTAssertEqual(persisted.actions.map(\.id), expectedOrder)
        XCTAssertEqual(persisted.actions.map(\.isEnabled), [true, true, true])
        XCTAssertEqual(fixture.notifications.postCount, 2)

        model.moveActionUp(.copyPath)

        XCTAssertEqual(model.actions.map(\.id), expectedOrder)
        XCTAssertEqual(fixture.notifications.postCount, 2)
        XCTAssertFalse(model.canMoveUp(.copyPath))
        XCTAssertTrue(model.canMoveDown(.copyPath))
        XCTAssertFalse(model.canMoveDown(.openInVSCode))
        XCTAssertTrue(model.canMoveUp(.openInVSCode))
    }

    func testMovingDownKeepsFlagsAndUpdatesPersistedOrder() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        model.setEnabled(false, for: .copyPath)
        XCTAssertEqual(fixture.notifications.postCount, 1)

        model.moveActionDown(.openInVSCode)

        XCTAssertEqual(model.actions.map(\.id), [.copyPath, .createFile, .openInVSCode])
        XCTAssertEqual(model.actions.map(\.isEnabled), [false, false, true])
        XCTAssertEqual(try fixture.configStore.load(), KontextConfig(actions: model.actions))
        XCTAssertEqual(fixture.notifications.postCount, 2)
    }

    func testLoadedConfigDrivesInitialActionOrder() throws {
        let fixture = try makeFixture()
        let saved = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: false),
            ActionEntry(id: .copyPath, isEnabled: true)
        ])
        try fixture.configStore.save(saved)

        let model = fixture.makeModel()

        XCTAssertEqual(model.actions, saved.actions)
        XCTAssertTrue(model.isEnabled(.createFile))
        XCTAssertFalse(model.isEnabled(.openInVSCode))
    }

    func testActionOutcomeUpdatesAndClearsActionErrorMessage() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertNil(model.actionErrorMessage)

        model.recordActionOutcome(.ignored)
        XCTAssertNil(model.actionErrorMessage)

        let failures: [ActionExecutionFailure] = [
            .vsCodeNotInstalled,
            .vsCodeLaunchFailed,
            .targetUnavailable,
            .destinationUnavailable,
            .templateNotFound,
            .fileCreationFailed
        ]
        var messages: [String] = []
        for failure in failures {
            model.recordActionOutcome(.failed(failure))
            let message = try XCTUnwrap(model.actionErrorMessage)
            XCTAssertFalse(message.isEmpty)
            messages.append(message)
        }
        XCTAssertEqual(Set(messages).count, failures.count, "Each action failure kind should surface a distinct message")

        let retainedMessage = model.actionErrorMessage
        model.recordActionOutcome(.ignored)
        XCTAssertEqual(model.actionErrorMessage, retainedMessage, "Ignored commands must not clear or alter existing action errors")

        model.refresh()
        XCTAssertEqual(model.actionErrorMessage, retainedMessage, "Opening or refreshing Settings must preserve the last action error")

        model.recordActionOutcome(.succeeded)
        XCTAssertNil(model.actionErrorMessage)
    }

    func testRefreshReloadsExternalActionOrderWithoutNotifyingAndNextTogglePreservesOrder() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertEqual(model.actions, KontextConfig.default.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)

        let externalStore = KontextConfigStore(fileURL: fixture.configURL)
        let reordered = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: false),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: true)
        ])
        try externalStore.save(reordered)

        model.refresh()

        XCTAssertEqual(model.actions, reordered.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertNil(model.configErrorMessage)

        model.setEnabled(true, for: .createFile)

        let expectedActions = [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: true)
        ]
        XCTAssertEqual(model.actions, expectedActions)
        XCTAssertEqual(try externalStore.load().actions, expectedActions)
        XCTAssertEqual(fixture.notifications.postCount, 1)
    }

    func testNewerSchemaVersionOnDiskIsProtectedAndRecoversAfterSupportedSchemaRestored() throws {
        let fixture = try makeFixture()
        let v2JSON = """
        {
          "schemaVersion": 2,
          "unknownFutureFlag": "preserve-me",
          "actions": [
            { "id": "openInVSCode", "isEnabled": true },
            { "id": "copyPath", "isEnabled": true },
            { "id": "createFile", "isEnabled": false }
          ]
        }
        """
        let v2Data = Data(v2JSON.utf8)
        try v2Data.write(to: fixture.configURL)

        let model = fixture.makeModel()
        let initialActions = model.actions
        XCTAssertEqual(initialActions.map(\.id), [.openInVSCode, .copyPath, .createFile])
        XCTAssertNotNil(model.configErrorMessage)
        XCTAssertEqual(fixture.notifications.postCount, 0)

        model.setEnabled(true, for: .createFile)
        model.moveActionUp(.copyPath)

        XCTAssertEqual(try Data(contentsOf: fixture.configURL), v2Data)
        XCTAssertEqual(model.actions, initialActions)
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertNotNil(model.configErrorMessage)

        let supported = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: false)
        ])
        try JSONEncoder().encode(supported).write(to: fixture.configURL)

        model.refresh()

        XCTAssertNil(model.configErrorMessage)
        XCTAssertEqual(model.actions, supported.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)

        model.setEnabled(true, for: .createFile)

        XCTAssertNil(model.configErrorMessage)
        XCTAssertTrue(model.isEnabled(.createFile))
        XCTAssertEqual(try fixture.configStore.load().actions, model.actions)
        XCTAssertEqual(fixture.notifications.postCount, 1)
    }

    func testExternalUpgradeToNewerSchemaAfterInitBlocksSaveWithoutOverwriting() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        let initialActions = model.actions
        XCTAssertNil(model.configErrorMessage)

        let v2JSON = """
        {
          "schemaVersion": 2,
          "futureSection": [1, 2, 3],
          "actions": [
            { "id": "copyPath", "isEnabled": true }
          ]
        }
        """
        let v2Data = Data(v2JSON.utf8)
        try v2Data.write(to: fixture.configURL)

        model.setEnabled(true, for: .createFile)

        XCTAssertEqual(try Data(contentsOf: fixture.configURL), v2Data)
        XCTAssertEqual(model.actions, initialActions)
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertNotNil(model.configErrorMessage)
    }

    func testSimulatedRenameFailureLeavesFileModelAndNotificationCountUnchanged() throws {
        let fixture = try makeFixture()
        let initial = KontextConfig(actions: [
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true),
            ActionEntry(id: .createFile, isEnabled: false)
        ])
        try fixture.configStore.save(initial)
        let initialBytes = try Data(contentsOf: fixture.configURL)

        let failingStore = KontextConfigStore(
            fileURL: fixture.configURL,
            replaceFile: { _, _, _ in EIO }
        )
        let model = fixture.makeModel(configStore: failingStore)
        XCTAssertEqual(model.actions, initial.actions)

        model.setEnabled(true, for: .createFile)

        XCTAssertEqual(try Data(contentsOf: fixture.configURL), initialBytes)
        XCTAssertEqual(model.actions, initial.actions)
        XCTAssertEqual(fixture.notifications.postCount, 0)
        XCTAssertNotNil(model.configErrorMessage)
        let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        XCTAssertEqual(entries, ["config.json"])
    }

    func testReorderAccessibilityLabelsAreDistinctAndLocalizedInEnglishAndRussian() throws {
        let fixture = try makeFixture()
        let cases: [(language: String, expectedTitles: [ActionID: String], upKeyword: String, downKeyword: String)] = [
            (
                language: "en",
                expectedTitles: [
                    .copyPath: "Copy Path",
                    .openInVSCode: "Open in VS Code",
                    .createFile: "New File"
                ],
                upKeyword: "up",
                downKeyword: "down"
            ),
            (
                language: "ru",
                expectedTitles: [
                    .copyPath: "Скопировать путь",
                    .openInVSCode: "Открыть в VS Code",
                    .createFile: "Создать файл"
                ],
                upKeyword: "выше",
                downKeyword: "ниже"
            )
        ]

        for testCase in cases {
            let bundle = try hostLocalizationBundle(language: testCase.language)
            let model = fixture.makeModel(bundle: bundle)
            var labels: [String] = []

            for entry in model.actions {
                let expectedTitle = try XCTUnwrap(testCase.expectedTitles[entry.id])
                XCTAssertEqual(model.actionTitle(for: entry.id), expectedTitle)

                let upLabel = model.reorderAccessibilityLabel(for: entry.id, direction: .up)
                let downLabel = model.reorderAccessibilityLabel(for: entry.id, direction: .down)

                XCTAssertTrue(upLabel.contains(expectedTitle), "[\(testCase.language)] Missing title in '\(upLabel)'")
                XCTAssertTrue(upLabel.localizedCaseInsensitiveContains(testCase.upKeyword), "[\(testCase.language)] Missing up direction in '\(upLabel)'")
                XCTAssertTrue(downLabel.contains(expectedTitle), "[\(testCase.language)] Missing title in '\(downLabel)'")
                XCTAssertTrue(downLabel.localizedCaseInsensitiveContains(testCase.downKeyword), "[\(testCase.language)] Missing down direction in '\(downLabel)'")

                labels.append(upLabel)
                labels.append(downLabel)
            }

            XCTAssertEqual(labels.count, 6)
            XCTAssertEqual(
                Set(labels).count,
                6,
                "[\(testCase.language)] All 6 reorder buttons must have distinct accessibility labels"
            )
        }
    }

    func testReorderPositionAccessibilityValueUpdatesAndPreservesBoundaryRules() throws {
        let fixture = try makeFixture()
        let enBundle = try hostLocalizationBundle(language: "en")
        let ruBundle = try hostLocalizationBundle(language: "ru")

        let enModel = fixture.makeModel(bundle: enBundle)
        XCTAssertEqual(enModel.actions.map(\.id), [.copyPath, .openInVSCode, .createFile])
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .copyPath), "Position 1 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .openInVSCode), "Position 2 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .createFile), "Position 3 of 3")
        XCTAssertFalse(enModel.canMoveUp(.copyPath))
        XCTAssertTrue(enModel.canMoveDown(.copyPath))
        XCTAssertTrue(enModel.canMoveUp(.openInVSCode))
        XCTAssertTrue(enModel.canMoveDown(.openInVSCode))
        XCTAssertTrue(enModel.canMoveUp(.createFile))
        XCTAssertFalse(enModel.canMoveDown(.createFile))

        enModel.moveActionUp(.createFile)
        XCTAssertEqual(enModel.actions.map(\.id), [.copyPath, .createFile, .openInVSCode])
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .copyPath), "Position 1 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .createFile), "Position 2 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .openInVSCode), "Position 3 of 3")
        XCTAssertFalse(enModel.canMoveUp(.copyPath))
        XCTAssertTrue(enModel.canMoveDown(.copyPath))
        XCTAssertTrue(enModel.canMoveUp(.createFile))
        XCTAssertTrue(enModel.canMoveDown(.createFile))
        XCTAssertTrue(enModel.canMoveUp(.openInVSCode))
        XCTAssertFalse(enModel.canMoveDown(.openInVSCode))

        enModel.moveActionDown(.copyPath)
        XCTAssertEqual(enModel.actions.map(\.id), [.createFile, .copyPath, .openInVSCode])
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .createFile), "Position 1 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .copyPath), "Position 2 of 3")
        XCTAssertEqual(enModel.actionPositionAccessibilityValue(for: .openInVSCode), "Position 3 of 3")
        XCTAssertFalse(enModel.canMoveUp(.createFile))
        XCTAssertTrue(enModel.canMoveDown(.createFile))
        XCTAssertTrue(enModel.canMoveUp(.copyPath))
        XCTAssertTrue(enModel.canMoveDown(.copyPath))
        XCTAssertTrue(enModel.canMoveUp(.openInVSCode))
        XCTAssertFalse(enModel.canMoveDown(.openInVSCode))

        let ruModel = fixture.makeModel(bundle: ruBundle)
        XCTAssertEqual(ruModel.actionPositionAccessibilityValue(for: .createFile), "Позиция 1 из 3")
        XCTAssertEqual(ruModel.actionPositionAccessibilityValue(for: .copyPath), "Позиция 2 из 3")
        XCTAssertEqual(ruModel.actionPositionAccessibilityValue(for: .openInVSCode), "Позиция 3 из 3")
    }

    // MARK: - VS Code detection

    func testReportsVSCodeAvailability() throws {
        let fixture = try makeFixture()
        let vscodeURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")

        let installed = fixture.makeModel(vsCodeLocator: FakeVSCodeLocator(url: vscodeURL))
        XCTAssertTrue(installed.isVSCodeInstalled)

        let locator = VSCodeLocatorSpy(url: nil)
        let missing = fixture.makeModel(vsCodeLocator: locator)
        XCTAssertFalse(missing.isVSCodeInstalled)

        locator.url = vscodeURL
        missing.refreshVSCodeStatus()
        XCTAssertTrue(missing.isVSCodeInstalled)
    }

    // MARK: - Templates

    func testOpenTemplatesFolderCreatesDirectoryAndOpensIt() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.openTemplatesFolder()

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.templatesURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertEqual(fixture.workspaceOpener.openedURLs, [fixture.templatesURL])
        XCTAssertNil(model.templatesErrorMessage)
    }

    func testOpenTemplatesFolderRefusesRegularFileAtPathWithoutOpeningOrModifyingIt() throws {
        let fixture = try makeFixture()
        let regularFileURL = URL(fileURLWithPath: fixture.templatesURL.path)
        let payload = Data("user-file-bytes".utf8)
        try payload.write(to: regularFileURL)
        let model = fixture.makeModel()

        model.openTemplatesFolder()

        XCTAssertTrue(fixture.workspaceOpener.openedURLs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: regularFileURL), payload)
        let errorMessage = try XCTUnwrap(model.templatesErrorMessage)
        XCTAssertFalse(errorMessage.isEmpty)
        XCTAssertFalse(errorMessage.contains(fixture.templatesURL.path))
        XCTAssertFalse(errorMessage.contains(fixture.directory.path))

        try FileManager.default.removeItem(at: regularFileURL)
        model.openTemplatesFolder()

        XCTAssertEqual(fixture.workspaceOpener.openedURLs, [fixture.templatesURL])
        XCTAssertNil(model.templatesErrorMessage)
    }

    func testOpenTemplatesFolderRefusesSymlinkToRegularFileAtPath() throws {
        let fixture = try makeFixture()
        let targetFileURL = fixture.directory.appendingPathComponent("target.txt")
        let payload = Data("symlink-target-bytes".utf8)
        try payload.write(to: targetFileURL)
        try FileManager.default.createSymbolicLink(
            atPath: fixture.templatesURL.path,
            withDestinationPath: targetFileURL.path
        )
        let model = fixture.makeModel()

        model.openTemplatesFolder()

        XCTAssertTrue(fixture.workspaceOpener.openedURLs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: targetFileURL), payload)
        let errorMessage = try XCTUnwrap(model.templatesErrorMessage)
        XCTAssertFalse(errorMessage.isEmpty)
        XCTAssertFalse(errorMessage.contains(fixture.templatesURL.path))
        XCTAssertFalse(errorMessage.contains(targetFileURL.path))
    }

    func testOpenTemplatesFolderReportsOpenerFailureAndClearsOnRetry() throws {
        let fixture = try makeFixture()
        fixture.workspaceOpener.shouldSucceed = false
        let model = fixture.makeModel()

        model.openTemplatesFolder()

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.templatesURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertEqual(fixture.workspaceOpener.openedURLs, [fixture.templatesURL])
        let errorMessage = try XCTUnwrap(model.templatesErrorMessage)
        XCTAssertFalse(errorMessage.isEmpty)
        XCTAssertFalse(errorMessage.contains(fixture.templatesURL.path))
        XCTAssertFalse(errorMessage.contains(fixture.directory.path))

        fixture.workspaceOpener.shouldSucceed = true
        model.openTemplatesFolder()

        XCTAssertEqual(fixture.workspaceOpener.openedURLs, [fixture.templatesURL, fixture.templatesURL])
        XCTAssertNil(model.templatesErrorMessage)
    }

    // MARK: - Finder extension

    func testRefreshingAndEnablingExtensionUpdatesStatus() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        fixture.extensionManager.statusAfterRegister = .enabled
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        fixture.extensionManager.status = .disabled
        model.refreshExtensionStatus()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .disabled)

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.registerCallCount, 1)
        XCTAssertEqual(fixture.extensionManager.recordSuccessfulRegistrationCallCount, 1)
        XCTAssertEqual(fixture.extensionManager.lastAppBundleURL, Bundle.main.bundleURL)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
        XCTAssertEqual(
            fixture.extensionManager.statusAtRegister,
            .disabled,
            "Registration runs before the status is refreshed"
        )
    }

    func testExtensionRegistrationFailureIsReportedAndStatusStillRefreshes() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        fixture.extensionManager.registerError = Self.pathBearingError
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        fixture.extensionManager.status = .disabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .disabled)
        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")

        fixture.extensionManager.registerError = nil
        fixture.extensionManager.statusAfterRegister = .enabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
    }

    func testRefreshExtensionStatusDuringReloadDoesNotLoseReloadErrorOrStatus() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .notRegistered)

        let started = expectation(description: "Reload task enters registerAndEnable")
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            started.fulfill()
        }
        fixture.extensionManager.registerGate = gate
        fixture.extensionManager.registerError = StubError(message: "Reload failed")
        fixture.extensionManager.status = .disabled

        model.reloadExtension()
        await fulfillment(of: [started], timeout: 2)

        let coalescedTask = model.refreshExtensionStatus()
        gate.signal()
        await coalescedTask.value
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testEnabledStatusRefreshClearsStaleExtensionErrorMessage() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .disabled
        let model = fixture.makeModel(refreshStatusOnInit: false)
        fixture.extensionManager.registerError = Self.pathBearingError
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .disabled)
        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")

        fixture.extensionManager.registerError = nil
        fixture.extensionManager.status = .enabled
        model.refreshExtensionStatus()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
    }

    func testStaleAutomaticRegistrationResultDoesNotOverwriteNewerReloadState() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshStatusOnInit: false)
        let staleToken = model.beginAutomaticExtensionRegistration()
        fixture.extensionManager.statusAfterRegister = .enabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .enabled)

        XCTAssertFalse(
            model.reportAutomaticExtensionRegistrationResult(succeeded: false, token: staleToken)
        )
        XCTAssertNil(model.extensionErrorMessage)

        fixture.extensionManager.status = .disabled
        fixture.extensionManager.statusAfterRegister = .disabled
        fixture.extensionManager.registerError = Self.pathBearingError
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")

        XCTAssertFalse(
            model.reportAutomaticExtensionRegistrationResult(succeeded: true, token: staleToken)
        )
        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")
        XCTAssertEqual(fixture.extensionManager.recordSuccessfulRegistrationCallCount, 1)
    }

    func testExtensionStatusRefreshIsOffMainActorAndDoesNotBlock() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .enabled
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryGate = gate
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            gate.signal()
        }
        let model = fixture.makeModel()

        XCTAssertEqual(
            model.extensionStatus,
            .unknown,
            "Cached status is returned immediately while the status query is still pending"
        )
        gate.signal()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertFalse(
            try XCTUnwrap(fixture.extensionManager.lastQueryWasOnMainThread),
            "Status queries must run off the main thread"
        )
    }

    func testOpenExtensionSettingsDelegatesToManager() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.openExtensionSettings()

        XCTAssertEqual(fixture.extensionManager.openSettingsCallCount, 1)
    }

    func testCoalescingConcurrentRefreshCallsInvokesSingleProbeAndAllowsSubsequentRefresh() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshStatusOnInit: false)
        fixture.extensionManager.status = .enabled

        let probeStarted = expectation(description: "First status probe starts")
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onQueryStart = {
            probeStarted.fulfill()
        }
        fixture.extensionManager.queryGate = gate

        for _ in 0..<20 {
            model.refresh()
        }

        await fulfillment(of: [probeStarted], timeout: 2)
        XCTAssertEqual(
            fixture.extensionManager.queryCallCount,
            1,
            "Concurrent refresh() calls must coalesce onto a single in-flight probe"
        )

        gate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.queryCallCount, 1)
        XCTAssertEqual(model.extensionStatus, .enabled)

        fixture.extensionManager.onQueryStart = nil
        fixture.extensionManager.queryGate = nil
        fixture.extensionManager.status = .disabled

        model.refresh()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(
            fixture.extensionManager.queryCallCount,
            2,
            "A refresh() after the in-flight probe finishes must start a fresh probe"
        )
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testForcedStatusProbeSupersedesInFlightProbe() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshStatusOnInit: false)

        let staleProbeStarted = expectation(description: "Stale status probe starts")
        let staleProbeGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryHandler = { callIndex in
            switch callIndex {
            case 1:
                staleProbeStarted.fulfill()
                staleProbeGate.wait()
                return .notRegistered
            case 2:
                return .enabled
            default:
                return .disabled
            }
        }

        let staleRefreshTask = model.refreshExtensionStatus()
        guard await XCTWaiter().fulfillment(of: [staleProbeStarted], timeout: 2) == .completed else {
            staleProbeGate.signal()
            return XCTFail("Stale status probe never started")
        }

        await model.refreshExtensionStatus(forceNewProbe: true).value
        XCTAssertEqual(model.extensionStatus, .enabled)
        staleProbeGate.signal()
        await staleRefreshTask.value
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertEqual(fixture.extensionManager.queryCallCount, 2)
    }

    func testStaleStatusResponseFinishingAfterReloadDoesNotOverwriteNewerStatus() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshStatusOnInit: false)

        let staleProbeStarted = expectation(description: "Stale status probe starts")
        let staleProbeGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryHandler = { callIndex in
            switch callIndex {
            case 1:
                staleProbeStarted.fulfill()
                staleProbeGate.wait()
                return .notRegistered
            case 2:
                return .enabled
            default:
                return .disabled
            }
        }

        let staleRefreshTask = model.refreshExtensionStatus()
        guard await XCTWaiter().fulfillment(of: [staleProbeStarted], timeout: 2) == .completed else {
            staleProbeGate.signal()
            return XCTFail("Stale status probe never started")
        }

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertFalse(model.isReloadingExtension)

        staleProbeGate.signal()
        await staleRefreshTask.value

        XCTAssertEqual(
            model.extensionStatus,
            .enabled,
            "Late status response from an older generation must not overwrite a newer result"
        )

        model.refresh()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testReloadExtensionExposesBusyStateAndResetsOnSuccessAndFailure() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshStatusOnInit: false)
        XCTAssertFalse(model.isReloadingExtension)

        let successStarted = expectation(description: "First reload enters registerAndEnable")
        let successGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            successStarted.fulfill()
        }
        fixture.extensionManager.registerGate = successGate
        fixture.extensionManager.statusAfterRegister = .enabled

        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)
        await fulfillment(of: [successStarted], timeout: 2)
        XCTAssertTrue(model.isReloadingExtension)

        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)

        successGate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertFalse(model.isReloadingExtension)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
        XCTAssertEqual(fixture.extensionManager.registerCallCount, 1)

        let failureStarted = expectation(description: "Second reload enters registerAndEnable")
        let failureGate = DispatchSemaphore(value: 0)
        fixture.extensionManager.onRegisterStart = {
            failureStarted.fulfill()
        }
        fixture.extensionManager.registerGate = failureGate
        fixture.extensionManager.registerError = StubError(message: "Registration failed")
        fixture.extensionManager.status = .notRegistered

        model.reloadExtension()
        XCTAssertTrue(model.isReloadingExtension)
        await fulfillment(of: [failureStarted], timeout: 2)
        XCTAssertTrue(model.isReloadingExtension)

        failureGate.signal()
        await model.waitForExtensionStatusRefresh()

        XCTAssertFalse(model.isReloadingExtension)
        XCTAssertEqual(model.extensionStatus, .notRegistered)
        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")
        XCTAssertEqual(fixture.extensionManager.registerCallCount, 2)
    }

    // MARK: - Login item

    func testLoginItemErrorIsReportedAndLeavesToggleOff() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.registerError = Self.pathBearingError
        let model = fixture.makeModel()
        XCTAssertFalse(model.launchAtLogin)

        model.setLaunchAtLogin(true)

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertEqual(model.loginItemErrorMessage, "Couldn't enable launch at login.")
        XCTAssertEqual(fixture.loginItemService.registerCount, 1)

        fixture.loginItemService.registerError = nil
        model.setLaunchAtLogin(true)

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertEqual(fixture.loginItemService.status, .enabled)
        XCTAssertEqual(fixture.loginItemService.registerCount, 2)
    }

    func testDisablingLaunchAtLoginUnregistersAndReportsErrors() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.status = .enabled
        let model = fixture.makeModel()
        XCTAssertTrue(model.launchAtLogin)

        model.setLaunchAtLogin(false)

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertEqual(fixture.loginItemService.unregisterCount, 1)

        fixture.loginItemService.status = .enabled
        fixture.loginItemService.unregisterError = Self.pathBearingError
        model.refreshLoginItemStatus()
        model.setLaunchAtLogin(false)

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertEqual(model.loginItemErrorMessage, "Couldn't disable launch at login.")

        fixture.loginItemService.unregisterError = nil
        model.setLaunchAtLogin(false)

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertNil(model.loginItemErrorMessage)
    }

    func testApprovalStateIsExposedAndSettingsOpenRequested() throws {
        let fixture = try makeFixture()
        fixture.loginItemService.status = .requiresApproval
        let model = fixture.makeModel()

        XCTAssertTrue(model.loginItemRequiresApproval)
        XCTAssertTrue(model.launchAtLogin)

        model.openLoginItemSettings()
        XCTAssertEqual(fixture.loginItemService.openSettingsCallCount, 1)
    }

    func testKnownLoginItemErrorsPreserveDistinctGuidanceAndClearOnSuccess() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        fixture.loginItemService.registerError = LoginItemError.applicationMustBeInstalled
        model.setLaunchAtLogin(true)
        let installMessage = try XCTUnwrap(model.loginItemErrorMessage)
        XCTAssertEqual(
            installMessage,
            "Move Kontext to the Applications folder and open it from there."
        )

        fixture.loginItemService.registerError = LoginItemError.foreignLaunchAgent
        model.setLaunchAtLogin(true)
        let conflictMessage = try XCTUnwrap(model.loginItemErrorMessage)
        XCTAssertEqual(
            conflictMessage,
            "The login item file is already owned by another application."
        )

        XCTAssertEqual(
            Set([
                installMessage,
                conflictMessage,
                "Couldn't enable launch at login.",
                "Couldn't disable launch at login."
            ]).count,
            4
        )

        fixture.loginItemService.registerError = nil
        model.setLaunchAtLogin(true)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertTrue(model.launchAtLogin)
    }

    // MARK: - Updates

    func testUpdateStatusMessageReflectsUpdateViewModelState() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()
        XCTAssertNil(model.updateStatusMessage)
        XCTAssertFalse(model.canCheckForUpdates)

        let checker = UpdateCheckerSpy()
        model.updates.attach(checker)
        XCTAssertTrue(model.canCheckForUpdates)
        model.updates.checkForUpdates()
        XCTAssertEqual(model.updateStatusMessage, "Checking for updates…")
        XCTAssertFalse(model.canCheckForUpdates)

        model.updates.handle(.noUpdateFound)
        XCTAssertEqual(model.updateStatusMessage, "Latest version installed")

        model.updates.checkForUpdates()
        model.updates.handle(.foundUpdate(version: "26.12.18.1"))
        XCTAssertEqual(model.updateStatusMessage, "Version 26.12.18.1 is available")

        model.updates.checkForUpdates()
        model.updates.handle(.failed(message: "Couldn't check"))
        XCTAssertEqual(model.updateStatusMessage, "Couldn't check")
    }

    func testCheckForUpdatesDelegatesToUpdateViewModel() throws {
        let fixture = try makeFixture()
        let checker = UpdateCheckerSpy()
        let model = fixture.makeModel()
        model.updates.attach(checker)

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertEqual(model.updates.state, .checking)
    }

    // MARK: - Startup preparation failures

    func testIPCTokenPreparationFailureSurfacesSafeMessageSurvivesRefreshAndClearsOnRetry() async throws {
        let fixture = try makeFixture()
        let secretPath = "/tmp/private-user/Library/Application Support/Kontext/.ipc.token.secret.tmp"
        let secretToken = "deadbeef0123456789abcdef0123456789abcdef0123456789abcdef01234567"
        fixture.tokenStore.ensureError = StubError(message: "\(secretPath) token=\(secretToken)")

        let model = fixture.makeModel()
        XCTAssertNil(model.ipcTokenErrorMessage)

        XCTAssertFalse(model.prepareIPCToken())
        let message = try XCTUnwrap(model.ipcTokenErrorMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.contains(secretPath))
        XCTAssertFalse(message.contains(secretToken))
        XCTAssertFalse(message.contains("writeFailed"))
        XCTAssertNil(model.extensionErrorMessage)

        model.refresh()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        model.retryIPCTokenPreparation()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        fixture.tokenStore.ensureError = nil
        model.retryIPCTokenPreparation()
        XCTAssertNil(model.ipcTokenErrorMessage)
    }

    func testAppDelegateStartupTokenFailureWithRealUnwritablePathNeverLeaksPathAndClearsOnRecovery() async throws {
        let fixture = try makeFixture()
        let blockingFileURL = fixture.directory.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockingFileURL)
        let unwritableTokenURL = blockingFileURL.appendingPathComponent("ipc.token")
        let realTokenStore = IPCTokenStore(fileURL: unwritableTokenURL)

        let extensionManager = FinderExtensionManager(
            runner: ProcessRunnerSpy(),
            userDefaults: InMemoryUserDefaults(),
            environment: [:]
        )

        let delegate = try makeIsolatedAppDelegate(
            root: fixture.directory,
            tokenStore: realTokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItemService: fixture.loginItemService
        )

        delegate.prepareSupportDirectory()

        let message = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertFalse(message.contains(fixture.directory.path))
        XCTAssertFalse(message.contains("not-a-directory"))
        XCTAssertFalse(message.contains("ipc.token"))

        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, message)

        try FileManager.default.removeItem(at: blockingFileURL)
        delegate.settings.retryIPCTokenPreparation()
        XCTAssertNil(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotNil(realTokenStore.readToken())
    }

    func testAutomaticExtensionRegistrationFailureSurfacesSafeMessageSurvivesRefreshAndClearsOnRecovery() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        let runner = ProcessRunnerSpy()
        let failedLsregister = ProcessResult(exitCode: 2, standardOutput: "/secret/lsregister/failure")
        let successfulStatusQuery = ProcessResult(exitCode: 0)
        runner.enqueue(failedLsregister)
        runner.enqueue(successfulStatusQuery)

        let extensionManager = FinderExtensionManager(
            runner: runner,
            userDefaults: InMemoryUserDefaults(),
            environment: [:]
        )

        let delegate = try makeIsolatedAppDelegate(
            root: fixture.directory,
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItemService: fixture.loginItemService,
            appBundleURL: appBundleURL
        )

        await delegate.registerExtensionIfNeeded()?.value
        await delegate.settings.waitForExtensionStatusRefresh()

        let regMessage = try XCTUnwrap(delegate.settings.extensionErrorMessage)
        XCTAssertFalse(regMessage.isEmpty)
        XCTAssertFalse(regMessage.contains(appBundleURL.path))
        XCTAssertFalse(regMessage.contains("lsregister"))
        XCTAssertFalse(regMessage.contains("pluginkit"))
        XCTAssertFalse(regMessage.contains("/secret/"))
        XCTAssertNil(delegate.settings.ipcTokenErrorMessage)

        fixture.tokenStore.ensureError = IPCTokenStoreError.atomicReplaceFailed(EACCES)
        delegate.prepareSupportDirectory()
        let tokenMessage = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotEqual(regMessage, tokenMessage)

        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.extensionErrorMessage, regMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)

        delegate.settings.reloadExtension()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(delegate.settings.extensionErrorMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)
    }

    func testNormalStartupAndSmokeSkipProduceNoFalseRegistrationError() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        let normalRunner = ProcessRunnerSpy()
        let normalManager = FinderExtensionManager(
            runner: normalRunner,
            userDefaults: InMemoryUserDefaults(),
            environment: [:]
        )
        let normalDelegate = try makeIsolatedAppDelegate(
            root: fixture.directory,
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: normalManager,
            loginItemService: fixture.loginItemService,
            appBundleURL: appBundleURL
        )

        normalDelegate.prepareSupportDirectory()
        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.ipcTokenErrorMessage)
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        let failingIfCalledRunner = ProcessRunnerSpy()
        failingIfCalledRunner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let skipManager = FinderExtensionManager(
            runner: failingIfCalledRunner,
            userDefaults: InMemoryUserDefaults(),
            environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
        )
        let skipDelegate = try makeIsolatedAppDelegate(
            root: fixture.directory,
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: skipManager,
            loginItemService: fixture.loginItemService,
            appBundleURL: appBundleURL
        )

        await skipDelegate.registerExtensionIfNeeded()?.value
        await skipDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(skipDelegate.settings.extensionErrorMessage)
    }

    // MARK: - Helpers

    private func makeFixture() throws -> Fixture {
        Fixture(directory: try makeTempDirectory(prefix: "kontext-settings"))
    }

    private func hostLocalizationBundle(language: String) throws -> Bundle {
        let lprojURL = repositoryRoot
            .appendingPathComponent("Sources/Kontext/Resources", isDirectory: true)
            .appendingPathComponent("\(language).lproj", isDirectory: true)
        return try XCTUnwrap(Bundle(url: lprojURL), "Unable to load \(language).lproj bundle at \(lprojURL.path)")
    }
}

@MainActor
private struct Fixture {
    let directory: URL
    let configURL: URL
    let templatesURL: URL
    let configStore: KontextConfigStore
    let tokenStore = IPCTokenStoreSpy()
    let notifications = NotificationPosterSpy()
    let extensionManager = FinderExtensionManagerSpy()
    let loginItemService = LoginItemServiceSpy()
    let workspaceOpener = WorkspaceOpenerSpy()

    init(directory: URL) {
        self.directory = directory
        configURL = directory.appendingPathComponent("config.json")
        templatesURL = directory.appendingPathComponent("Templates", isDirectory: true)
        configStore = KontextConfigStore(fileURL: configURL)
    }

    func makeModel(
        configStore: KontextConfigStore? = nil,
        vsCodeLocator: any VSCodeLocating = FakeVSCodeLocator(url: nil),
        updates: UpdateViewModel = UpdateViewModel(),
        bundle: Bundle = .main,
        refreshStatusOnInit: Bool = true
    ) -> SettingsViewModel {
        SettingsViewModel(
            configStore: configStore ?? self.configStore,
            tokenStore: tokenStore,
            vsCodeLocator: vsCodeLocator,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: loginItemService),
            updates: updates,
            notifications: notifications,
            workspaceOpener: workspaceOpener,
            appBundleURL: Bundle.main.bundleURL,
            templatesDirectoryURL: templatesURL,
            bundle: bundle,
            refreshStatusOnInit: refreshStatusOnInit
        )
    }
}

private final class IPCTokenStoreSpy: IPCTokenManaging {
    var ensureError: Error?
    private let token = String(repeating: "a", count: IPCTokenStore.tokenHexLength)

    @discardableResult
    func ensureToken() throws -> String {
        if let ensureError {
            throw ensureError
        }
        return token
    }

    func readToken() -> String? {
        token
    }
}

private struct StubError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class VSCodeLocatorSpy: VSCodeLocating, @unchecked Sendable {
    private let lock = NSLock()
    private var storedURL: URL?

    init(url: URL?) {
        storedURL = url
    }

    var url: URL? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedURL
        }
        set {
            lock.lock()
            storedURL = newValue
            lock.unlock()
        }
    }

    func locateVSCode() -> URL? { url }
}

@dynamicMemberLookup
private final class FinderExtensionManagerSpy: FinderExtensionManaging {
    struct State {
        var status: FinderExtensionManager.Status = .unknown
        var statusAfterRegister: FinderExtensionManager.Status = .unknown
        var registerError: Error?
        var onQueryStart: (@Sendable () -> Void)?
        var queryGate: DispatchSemaphore?
        var queryHandler: (@Sendable (Int) -> FinderExtensionManager.Status)?
        var onRegisterStart: (@Sendable () -> Void)?
        var registerGate: DispatchSemaphore?
        var queryCallCount = 0
        var registerCallCount = 0
        var recordSuccessfulRegistrationCallCount = 0
        var openSettingsCallCount = 0
        var lastAppBundleURL: URL?
        var statusAtRegister: FinderExtensionManager.Status?
        var lastQueryWasOnMainThread: Bool?
    }

    private let state = LockedTestState(State())

    subscript<Member>(dynamicMember keyPath: WritableKeyPath<State, Member>) -> Member {
        get { state.value[keyPath: keyPath] }
        set { state.withLock { $0[keyPath: keyPath] = newValue } }
    }

    func currentStatus() -> FinderExtensionManager.Status {
        let snapshot = state.withLock { state -> State in
            state.queryCallCount += 1
            state.lastQueryWasOnMainThread = Thread.isMainThread
            return state
        }
        if let handler = snapshot.queryHandler {
            return handler(snapshot.queryCallCount)
        }
        snapshot.onQueryStart?()
        snapshot.queryGate?.wait()
        return snapshot.status
    }

    func registerAndEnable(appBundleURL: URL) throws {
        let snapshot = state.value
        snapshot.onRegisterStart?()
        snapshot.registerGate?.wait()

        try state.withLock { state in
            state.registerCallCount += 1
            state.lastAppBundleURL = appBundleURL
            state.statusAtRegister = state.status
            if let registerError = state.registerError {
                throw registerError
            }
            state.status = state.statusAfterRegister
        }
    }

    func recordSuccessfulRegistration(currentVersion: String, appBundleURL: URL) {
        state.withLock { $0.recordSuccessfulRegistrationCallCount += 1 }
    }

    func openExtensionSettings() {
        state.withLock { $0.openSettingsCallCount += 1 }
    }
}
