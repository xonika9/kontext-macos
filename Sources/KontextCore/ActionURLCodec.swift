import Foundation

public struct KontextCommand: Equatable, Sendable {
    public var action: ActionID
    public var targets: [URL]
    public var templateID: String?
    public var token: String

    public init(action: ActionID, targets: [URL], templateID: String? = nil, token: String) {
        self.action = action
        self.targets = targets
        self.templateID = templateID
        self.token = token
    }
}

public enum ActionURLCodecError: Error, Equatable, Sendable {
    case encodingFailed
    case malformedURL
    case invalidScheme(String?)
    case invalidHost(String?)
    case urlTooLarge(Int)
    case invalidAction(String?)
    case missingToken
    case tokenMismatch
    case missingTargets
    case invalidTarget(String)
    case pathTraversal(String)
}

public enum ActionURLCodec {
    public static let maxEncodedURLBytes = 256 * 1024

    private enum QueryKey {
        static let action = "action"
        static let token = "token"
        static let target = "target"
        static let template = "template"
    }

    public static func encode(_ command: KontextCommand) throws -> URL {
        try validateTargets(command.targets)
        guard !command.token.isEmpty else {
            throw ActionURLCodecError.missingToken
        }

        var components = URLComponents()
        components.scheme = KontextConstants.urlScheme
        components.host = KontextConstants.urlHost

        var queryItems = [URLQueryItem(name: QueryKey.action, value: command.action.rawValue)]
        if let templateID = command.templateID, !templateID.isEmpty {
            queryItems.append(URLQueryItem(name: QueryKey.template, value: templateID))
        }
        queryItems.append(URLQueryItem(name: QueryKey.token, value: command.token))
        for target in command.targets {
            queryItems.append(URLQueryItem(name: QueryKey.target, value: target.path))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw ActionURLCodecError.encodingFailed
        }

        let byteCount = url.absoluteString.utf8.count
        guard byteCount <= maxEncodedURLBytes else {
            throw ActionURLCodecError.urlTooLarge(byteCount)
        }
        return url
    }

    public static func decode(_ url: URL, expectedToken: String? = nil) throws -> KontextCommand {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ActionURLCodecError.malformedURL
        }
        guard components.scheme == KontextConstants.urlScheme else {
            throw ActionURLCodecError.invalidScheme(components.scheme)
        }
        guard components.host == KontextConstants.urlHost else {
            throw ActionURLCodecError.invalidHost(components.host)
        }

        let byteCount = url.absoluteString.utf8.count
        guard byteCount <= maxEncodedURLBytes else {
            throw ActionURLCodecError.urlTooLarge(byteCount)
        }

        let queryItems = components.queryItems ?? []
        let actionRaw = queryItems.first { $0.name == QueryKey.action }?.value
        guard let actionRaw, let action = ActionID(rawValue: actionRaw) else {
            throw ActionURLCodecError.invalidAction(actionRaw)
        }

        let token = queryItems.first { $0.name == QueryKey.token }?.value ?? ""
        guard !token.isEmpty else {
            throw ActionURLCodecError.missingToken
        }
        if let expectedToken {
            guard !expectedToken.isEmpty, IPCTokenStore.constantTimeEquals(token, expectedToken) else {
                throw ActionURLCodecError.tokenMismatch
            }
        }

        let targetValues = queryItems.filter { $0.name == QueryKey.target }.map { $0.value ?? "" }
        guard !targetValues.isEmpty else {
            throw ActionURLCodecError.missingTargets
        }

        var targets: [URL] = []
        targets.reserveCapacity(targetValues.count)
        for path in targetValues {
            try validateTargetPath(path)
            targets.append(URL(fileURLWithPath: path, isDirectory: false))
        }

        let templateValue = queryItems.first { $0.name == QueryKey.template }?.value
        let templateID = (templateValue?.isEmpty == false) ? templateValue : nil

        return KontextCommand(action: action, targets: targets, templateID: templateID, token: token)
    }

    private static func validateTargets(_ targets: [URL]) throws {
        guard !targets.isEmpty else {
            throw ActionURLCodecError.missingTargets
        }
        for target in targets {
            try validateTargetPath(target.path)
        }
    }

    private static func validateTargetPath(_ path: String) throws {
        guard path.hasPrefix("/") else {
            throw ActionURLCodecError.invalidTarget(path)
        }
        if path.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
            throw ActionURLCodecError.pathTraversal(path)
        }
    }
}
