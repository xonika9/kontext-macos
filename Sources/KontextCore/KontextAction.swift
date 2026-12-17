import Foundation

public enum KontextAction {
    public static let defaultDescriptors: [ActionDescriptor] = [
        ActionDescriptor(
            id: .copyPath,
            localizationKey: "action.copyPath",
            symbolName: "doc.on.doc",
            defaultEnabled: true,
            supportedContexts: [.items, .container, .toolbar]
        ),
        ActionDescriptor(
            id: .openInVSCode,
            localizationKey: "action.openInVSCode",
            symbolName: "chevron.left.forwardslash.chevron.right",
            defaultEnabled: true,
            supportedContexts: [.items, .container, .toolbar]
        ),
        ActionDescriptor(
            id: .createFile,
            localizationKey: "action.createFile",
            symbolName: "doc.badge.plus",
            defaultEnabled: false,
            supportedContexts: [.items, .container, .toolbar]
        )
    ]

    public static func descriptor(for id: ActionID) -> ActionDescriptor? {
        defaultDescriptors.first { $0.id == id }
    }
}

public enum ActionID: String, Codable, Sendable, Hashable, CaseIterable {
    case copyPath
    case openInVSCode
    case createFile
}

public struct ActionDescriptor: Codable, Equatable, Hashable, Sendable {
    public let id: ActionID
    public let localizationKey: String
    public let symbolName: String
    public let defaultEnabled: Bool
    public let supportedContexts: Set<MenuKind>

    public init(
        id: ActionID,
        localizationKey: String,
        symbolName: String,
        defaultEnabled: Bool,
        supportedContexts: Set<MenuKind>
    ) {
        self.id = id
        self.localizationKey = localizationKey
        self.symbolName = symbolName
        self.defaultEnabled = defaultEnabled
        self.supportedContexts = supportedContexts
    }
}
