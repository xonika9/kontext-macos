import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

@MainActor
final class SettingsViewModelTests: XCTestCase {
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

    func testSettingSameEnabledStateDoesNotWriteOrNotify() {
        let fixture = try? makeFixture()
        guard let fixture else {
            return XCTFail("Unable to create fixture")
        }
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
        XCTAssertEqual(fixture.extensionManager.lastAppBundleURL, Bundle.main.bundleURL)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
        XCTAssertEqual(
            fixture.extensionManager.statusRequestsAtRegister,
            .disabled,
            "Registration runs before the status is refreshed"
        )
    }

    func testExtensionRegistrationFailureIsReportedAndStatusStillRefreshes() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .notRegistered
        fixture.extensionManager.registerError = StubError(message: "Registration failed")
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

        // Simulates reopening the Settings popover while reloadExtension() is in flight.
        let coalescedTask = model.refreshExtensionStatus()
        gate.signal()
        await coalescedTask.value
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(model.extensionErrorMessage, "Couldn't register the Finder extension.")
        XCTAssertEqual(model.extensionStatus, .disabled)
    }

    func testExtensionStatusRefreshIsOffMainActorAndDoesNotBlock() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .enabled
        let gate = DispatchSemaphore(value: 0)
        fixture.extensionManager.queryGate = gate
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            gate.signal()
        }
        let model = fixture.makeModel()

        XCTAssertEqual(
            model.extensionStatus,
            .unknown,
            "Cached status is returned immediately while the status query is still pending"
        )
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertFalse(
            try XCTUnwrap(fixture.extensionManager.lastQueryWasOnMainThread),
            "Status queries must run off the main thread"
        )
    }

    func testExtensionRegistrationTimeoutReleasesInProgressGuardAndAllowsImmediateRetry() async throws {
        let fixture = try makeFixture()
        fixture.extensionManager.status = .unknown
        fixture.extensionManager.registerError = SystemProcessRunnerError.timedOut
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.registerCallCount, 1)
        XCTAssertEqual(model.extensionStatus, .unknown)
        XCTAssertEqual(model.extensionErrorMessage, SystemProcessRunnerError.timedOut.localizedDescription)
        XCTAssertFalse(try XCTUnwrap(model.extensionErrorMessage).contains("/usr/bin/pluginkit"))
        XCTAssertFalse(try XCTUnwrap(model.extensionErrorMessage).contains("lsregister"))

        fixture.extensionManager.registerError = nil
        fixture.extensionManager.statusAfterRegister = .enabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()

        XCTAssertEqual(fixture.extensionManager.registerCallCount, 2)
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertNil(model.extensionErrorMessage)
    }

    func testOpenExtensionSettingsDelegatesToManager() throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel()

        model.openExtensionSettings()

        XCTAssertEqual(fixture.extensionManager.openSettingsCallCount, 1)
    }

    func testCoalescingConcurrentRefreshCallsInvokesSingleProbeAndAllowsSubsequentRefresh() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshExtensionOnInit: false)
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
        let model = fixture.makeModel(refreshExtensionOnInit: false)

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
        await fulfillment(of: [staleProbeStarted], timeout: 2)

        await model.refreshExtensionStatus(forceNewProbe: true).value
        XCTAssertEqual(model.extensionStatus, .enabled)
        staleProbeGate.signal()
        await staleRefreshTask.value
        XCTAssertEqual(model.extensionStatus, .enabled)
        XCTAssertEqual(fixture.extensionManager.queryCallCount, 2)
    }

    func testStaleStatusResponseFinishingAfterReloadDoesNotOverwriteNewerStatus() async throws {
        let fixture = try makeFixture()
        let model = fixture.makeModel(refreshExtensionOnInit: false)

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
        await fulfillment(of: [staleProbeStarted], timeout: 2)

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
        let model = fixture.makeModel(refreshExtensionOnInit: false)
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

        // Second click while busy is ignored without resetting busy state.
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
        fixture.loginItemService.registerError = StubError(message: "Login item failed")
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
        fixture.loginItemService.unregisterError = StubError(message: "Couldn't disable")
        model.refreshLoginItemStatus()
        model.setLaunchAtLogin(false)

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertEqual(model.loginItemErrorMessage, "Couldn't disable launch at login.")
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

    func testExternalErrorsDoNotLeakPathMarkersIntoSettingsUI() async throws {
        let pathMarker = "/tmp/synthetic-user/Library/LaunchAgents/dev.gotacat.Kontext.plist"
        let leakedError = StubError(message: "Operation failed at \(pathMarker)")

        let fixture = try makeFixture()
        fixture.extensionManager.status = .disabled
        fixture.extensionManager.registerError = leakedError
        let model = fixture.makeModel()
        await model.waitForExtensionStatusRefresh()

        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()
        let extensionError = try XCTUnwrap(model.extensionErrorMessage)
        XCTAssertFalse(extensionError.contains(pathMarker))
        XCTAssertEqual(extensionError, "Couldn't register the Finder extension.")

        fixture.extensionManager.registerError = nil
        fixture.extensionManager.statusAfterRegister = .enabled
        model.reloadExtension()
        await model.waitForExtensionStatusRefresh()
        XCTAssertNil(model.extensionErrorMessage)

        fixture.loginItemService.registerError = leakedError
        model.setLaunchAtLogin(true)
        let enableError = try XCTUnwrap(model.loginItemErrorMessage)
        XCTAssertFalse(enableError.contains(pathMarker))
        XCTAssertEqual(enableError, "Couldn't enable launch at login.")

        fixture.loginItemService.registerError = nil
        model.setLaunchAtLogin(true)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertTrue(model.launchAtLogin)

        fixture.loginItemService.unregisterError = leakedError
        model.setLaunchAtLogin(false)
        let disableError = try XCTUnwrap(model.loginItemErrorMessage)
        XCTAssertFalse(disableError.contains(pathMarker))
        XCTAssertEqual(disableError, "Couldn't disable launch at login.")
        XCTAssertNotEqual(enableError, disableError)

        fixture.loginItemService.unregisterError = nil
        model.setLaunchAtLogin(false)
        XCTAssertNil(model.loginItemErrorMessage)
        XCTAssertFalse(model.launchAtLogin)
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
        XCTAssertFalse(model.updateStatusIsError)
        XCTAssertFalse(model.canCheckForUpdates)

        let checker = UpdateCheckerSpy()
        model.updates.attach(checker)
        XCTAssertTrue(model.canCheckForUpdates)
        model.updates.checkForUpdates()
        XCTAssertEqual(model.updateStatusMessage, "Checking for updates…")
        XCTAssertFalse(model.canCheckForUpdates)

        model.updates.handle(.noUpdateFound)
        XCTAssertEqual(model.updateStatusMessage, "Kontext is up to date.")
        XCTAssertFalse(model.updateStatusIsError)

        model.updates.checkForUpdates()
        model.updates.handle(.foundUpdate(version: "26.12.18.1"))
        XCTAssertEqual(model.updateStatusMessage, "Version 26.12.18.1 is available.")

        model.updates.checkForUpdates()
        model.updates.handle(.failed(message: "Couldn't check"))
        XCTAssertEqual(model.updateStatusMessage, "Couldn't check")
        XCTAssertTrue(model.updateStatusIsError)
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

    func testInstalledVersionComesFromUpdateViewModel() throws {
        let fixture = try makeFixture()
        let updates = UpdateViewModel(installedVersion: "26.12.17.1", canonicalVersion: "26.12.17.1")
        let model = fixture.makeModel(updates: updates)
        XCTAssertEqual(model.installedVersion, "26.12.17.1")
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

        // Routine refresh (e.g. reopening the Settings popover) must not erase the unresolved failure.
        model.refresh()
        await model.waitForExtensionStatusRefresh()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        // Failed retry keeps the error active.
        model.retryIPCTokenPreparation()
        XCTAssertEqual(model.ipcTokenErrorMessage, message)

        // Successful retry clears the error cleanly.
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

        let suiteName = "KontextTests.StartupToken.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        let extensionManager = FinderExtensionManager(
            runner: StartupProcessRunnerSpy(),
            userDefaults: defaults,
            environment: [:]
        )

        let delegate = AppDelegate(
            tokenStore: realTokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: fixture.directory,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        delegate.prepareSupportDirectory()

        let message = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertFalse(message.contains(fixture.directory.path))
        XCTAssertFalse(message.contains("not-a-directory"))
        XCTAssertFalse(message.contains("ipc.token"))

        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, message)

        // Remove the blocking file so the parent directory can be created on retry.
        try FileManager.default.removeItem(at: blockingFileURL)
        delegate.settings.retryIPCTokenPreparation()
        XCTAssertNil(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotNil(realTokenStore.readToken())
    }

    func testAutomaticExtensionRegistrationFailureSurfacesSafeMessageSurvivesRefreshAndClearsOnRecovery() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        let suiteName = "KontextTests.AutoRegFail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }

        let runner = StartupProcessRunnerSpy()
        // lsregister fails during automatic registration; pluginkit status query succeeds.
        runner.enqueue(ProcessResult(exitCode: 2, standardOutput: "", standardError: "/secret/lsregister/failure"))
        runner.enqueue(ProcessResult(exitCode: 0, standardOutput: ""))

        let extensionManager = FinderExtensionManager(
            runner: runner,
            userDefaults: defaults,
            environment: [:]
        )

        let delegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: extensionManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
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

        // Distinct from IPC token failure message.
        fixture.tokenStore.ensureError = IPCTokenStoreError.atomicReplaceFailed(EACCES)
        delegate.prepareSupportDirectory()
        let tokenMessage = try XCTUnwrap(delegate.settings.ipcTokenErrorMessage)
        XCTAssertNotEqual(regMessage, tokenMessage)

        // Routine refresh must not erase either unresolved startup failure.
        delegate.settings.refresh()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertEqual(delegate.settings.extensionErrorMessage, regMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)

        // Successful Reload clears the automatic registration failure while keeping unrelated token failure intact.
        delegate.settings.reloadExtension()
        await delegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(delegate.settings.extensionErrorMessage)
        XCTAssertEqual(delegate.settings.ipcTokenErrorMessage, tokenMessage)
    }

    func testNormalStartupAndSmokeSkipProduceNoFalseRegistrationError() async throws {
        let fixture = try makeFixture()
        let appBundleURL = try makeFakeAppBundle(in: fixture.directory)

        // 1. Normal startup (first registration succeeds) -> no error.
        let normalSuite = "KontextTests.AutoRegNormal.\(UUID().uuidString)"
        let normalDefaults = try XCTUnwrap(UserDefaults(suiteName: normalSuite))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: normalSuite)
        }
        let normalRunner = StartupProcessRunnerSpy()
        let normalManager = FinderExtensionManager(
            runner: normalRunner,
            userDefaults: normalDefaults,
            environment: [:]
        )
        let normalDelegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: normalManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
        )

        normalDelegate.prepareSupportDirectory()
        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.ipcTokenErrorMessage)
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        // 2. Subsequent startup with matching registered version (deliberate skip) -> no error.
        await normalDelegate.registerExtensionIfNeeded()?.value
        await normalDelegate.settings.waitForExtensionStatusRefresh()
        XCTAssertNil(normalDelegate.settings.extensionErrorMessage)

        // 3. KONTEXT_SMOKE_SKIP_REGISTRATION=1 (deliberate skip) -> no error even if runner would fail.
        let skipSuite = "KontextTests.AutoRegSkip.\(UUID().uuidString)"
        let skipDefaults = try XCTUnwrap(UserDefaults(suiteName: skipSuite))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: skipSuite)
        }
        let failingIfCalledRunner = StartupProcessRunnerSpy()
        failingIfCalledRunner.enqueue(ProcessResult(exitCode: 1, standardOutput: ""))
        let skipManager = FinderExtensionManager(
            runner: failingIfCalledRunner,
            userDefaults: skipDefaults,
            environment: [FinderExtensionManager.smokeSkipRegistrationEnvironmentKey: "1"]
        )
        let skipDelegate = AppDelegate(
            tokenStore: fixture.tokenStore,
            configStore: fixture.configStore,
            extensionManager: skipManager,
            loginItem: LoginItemController(service: fixture.loginItemService),
            updates: UpdateViewModel(),
            executor: ActionExecutor(),
            appBundleURL: appBundleURL,
            templatesDirectoryURL: fixture.templatesURL,
            currentVersion: "26.12.18.1"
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
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let lprojURL = repositoryRoot
            .appendingPathComponent("Sources/Kontext/Resources", isDirectory: true)
            .appendingPathComponent("\(language).lproj", isDirectory: true)
        return try XCTUnwrap(Bundle(url: lprojURL), "Unable to load \(language).lproj bundle at \(lprojURL.path)")
    }

    private func makeFakeAppBundle(in directory: URL) throws -> URL {
        let appBundleURL = directory.appendingPathComponent("Kontext.app", isDirectory: true)
        let appexURL = appBundleURL.appendingPathComponent(
            FinderExtensionManager.appExtensionRelativePath,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: appexURL, withIntermediateDirectories: true)
        return appBundleURL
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
        refreshExtensionOnInit: Bool = true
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
            refreshExtensionOnInit: refreshExtensionOnInit
        )
    }
}

private final class IPCTokenStoreSpy: IPCTokenManaging {
    var ensureError: Error?
    var token: String? = String(repeating: "a", count: IPCTokenStore.tokenHexLength)
    private(set) var ensureCallCount = 0

    @discardableResult
    func ensureToken() throws -> String {
        ensureCallCount += 1
        if let ensureError {
            throw ensureError
        }
        let resolved = token ?? IPCTokenStore.generateToken()
        token = resolved
        return resolved
    }

    func readToken() -> String? {
        token
    }
}

private final class StartupProcessRunnerSpy: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedResults: [ProcessResult] = []

    func enqueue(_ result: ProcessResult) {
        lock.lock()
        queuedResults.append(result)
        lock.unlock()
    }

    func run(executablePath: String, arguments: [String]) throws -> ProcessResult {
        _ = executablePath
        _ = arguments
        lock.lock()
        let result = queuedResults.isEmpty ? ProcessResult(exitCode: 0) : queuedResults.removeFirst()
        lock.unlock()
        return result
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

private final class NotificationPosterSpy: NotificationPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var postCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func postConfigChanged() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class WorkspaceOpenerSpy: WorkspaceOpening {
    var shouldSucceed = true
    private(set) var openedURLs: [URL] = []

    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return shouldSucceed
    }
}

private final class FinderExtensionManagerSpy: FinderExtensionManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatus: FinderExtensionManager.Status = .unknown
    private var storedRegisterError: Error?
    private var storedRegisterCallCount = 0
    private var storedQueryCallCount = 0
    private var storedOpenSettingsCallCount = 0
    private var storedLastAppBundleURL: URL?
    private var storedStatusRequestsAtRegister: FinderExtensionManager.Status?
    private var storedOnQueryStart: (@Sendable () -> Void)?
    private var storedQueryGate: DispatchSemaphore?
    private var storedQueryHandler: (@Sendable (Int) -> FinderExtensionManager.Status)?
    private var storedOnRegisterStart: (@Sendable () -> Void)?
    private var storedRegisterGate: DispatchSemaphore?
    private var storedLastQueryWasOnMainThread: Bool?

    var onQueryStart: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnQueryStart
        }
        set {
            lock.lock()
            storedOnQueryStart = newValue
            lock.unlock()
        }
    }

    var queryGate: DispatchSemaphore? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedQueryGate
        }
        set {
            lock.lock()
            storedQueryGate = newValue
            lock.unlock()
        }
    }

    var queryHandler: (@Sendable (Int) -> FinderExtensionManager.Status)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedQueryHandler
        }
        set {
            lock.lock()
            storedQueryHandler = newValue
            lock.unlock()
        }
    }

    var queryCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedQueryCallCount
    }

    var onRegisterStart: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnRegisterStart
        }
        set {
            lock.lock()
            storedOnRegisterStart = newValue
            lock.unlock()
        }
    }

    var registerGate: DispatchSemaphore? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedRegisterGate
        }
        set {
            lock.lock()
            storedRegisterGate = newValue
            lock.unlock()
        }
    }

    var lastQueryWasOnMainThread: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastQueryWasOnMainThread
    }

    var status: FinderExtensionManager.Status {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedStatus
        }
        set {
            lock.lock()
            storedStatus = newValue
            lock.unlock()
        }
    }

    var registerError: Error? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedRegisterError
        }
        set {
            lock.lock()
            storedRegisterError = newValue
            lock.unlock()
        }
    }

    var statusAfterRegister: FinderExtensionManager.Status = .unknown

    var registerCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedRegisterCallCount
    }

    var openSettingsCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedOpenSettingsCallCount
    }

    var lastAppBundleURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastAppBundleURL
    }

    var statusRequestsAtRegister: FinderExtensionManager.Status? {
        lock.lock()
        defer { lock.unlock() }
        return storedStatusRequestsAtRegister
    }

    func currentStatus() -> FinderExtensionManager.Status {
        lock.lock()
        storedQueryCallCount += 1
        let callIndex = storedQueryCallCount
        let current = storedStatus
        let onStart = storedOnQueryStart
        let gate = storedQueryGate
        let handler = storedQueryHandler
        storedLastQueryWasOnMainThread = Thread.isMainThread
        lock.unlock()
        if let handler {
            return handler(callIndex)
        }
        onStart?()
        gate?.wait()
        return current
    }

    func registerAndEnable(appBundleURL: URL) throws {
        lock.lock()
        let onStart = storedOnRegisterStart
        let gate = storedRegisterGate
        lock.unlock()

        onStart?()
        gate?.wait()

        lock.lock()
        let error = storedRegisterError
        storedRegisterCallCount += 1
        storedLastAppBundleURL = appBundleURL
        storedStatusRequestsAtRegister = storedStatus
        let nextStatus = statusAfterRegister
        if error == nil {
            storedStatus = nextStatus
        }
        lock.unlock()
        if let error {
            throw error
        }
    }

    func openExtensionSettings() {
        lock.lock()
        storedOpenSettingsCallCount += 1
        lock.unlock()
    }
}

@MainActor
private final class LoginItemServiceSpy: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCallCount = 0

    func register() throws {
        registerCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError {
            throw unregisterError
        }
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCallCount += 1
    }
}
