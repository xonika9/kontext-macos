import XCTest
@testable import KontextCore

final class FinderMenuActionsTests: XCTestCase {
    private let allEnabled = KontextConfig(actions: [
        ActionEntry(id: .copyPath, isEnabled: true),
        ActionEntry(id: .openInVSCode, isEnabled: true),
        ActionEntry(id: .createFile, isEnabled: true)
    ])

    func testDisabledActionsAreHidden() {
        for disabled in ActionID.allCases {
            var config = allEnabled
            config.actions = config.actions.map {
                ActionEntry(id: $0.id, isEnabled: $0.id != disabled)
            }
            XCTAssertEqual(
                visibleIDs(config: config),
                allEnabled.actions.map(\.id).filter { $0 != disabled }
            )
        }

        let allDisabled = KontextConfig(
            actions: allEnabled.actions.map { ActionEntry(id: $0.id, isEnabled: false) }
        )
        XCTAssertEqual(visibleIDs(config: allDisabled), [])
    }

    func testActionsAppearInEveryContextExceptSidebar() {
        for menuKind in [MenuKind.items, .container, .toolbar] {
            XCTAssertEqual(
                visibleIDs(menuKind: menuKind),
                [.copyPath, .openInVSCode, .createFile],
                "Unexpected actions for \(menuKind)"
            )
        }
        XCTAssertEqual(visibleIDs(menuKind: .sidebar), [])
    }

    func testMissingVSCodeHidesOnlyOpenInVSCode() {
        XCTAssertEqual(visibleIDs(isVSCodeAvailable: false), [.copyPath, .createFile])
    }

    func testEmptyTemplatesHideOnlyCreateFile() {
        XCTAssertEqual(visibleIDs(templates: []), [.copyPath, .openInVSCode])
    }

    func testConfiguredOrderIsPreservedWithMatchingDescriptors() {
        let config = KontextConfig(actions: [
            ActionEntry(id: .createFile, isEnabled: true),
            ActionEntry(id: .copyPath, isEnabled: true),
            ActionEntry(id: .openInVSCode, isEnabled: true)
        ])

        let actions = FinderMenuActions.visibleActions(
            config: config,
            menuKind: .items,
            isVSCodeAvailable: true,
            templates: FileTemplateCatalog.builtInTemplates
        )

        XCTAssertEqual(
            actions.map(\.localizationKey),
            ["action.createFile", "action.copyPath", "action.openInVSCode"]
        )
    }

    private func visibleIDs(
        config: KontextConfig? = nil,
        menuKind: MenuKind = .items,
        isVSCodeAvailable: Bool = true,
        templates: [FileTemplate] = FileTemplateCatalog.builtInTemplates
    ) -> [ActionID] {
        FinderMenuActions.visibleActions(
            config: config ?? allEnabled,
            menuKind: menuKind,
            isVSCodeAvailable: isVSCodeAvailable,
            templates: templates
        ).map(\.id)
    }
}
