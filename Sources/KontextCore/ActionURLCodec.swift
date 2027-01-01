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
    case invalidScheme
    case invalidHost
    case urlTooLarge(Int)
    case duplicateParameter(String)
    case invalidAction
    case missingToken
    case tokenMismatch
    case missingTargets
    case invalidTarget
    case pathTraversal
    case invalidTemplate
}

public enum ActionURLCodec {
    public static let maxEncodedURLBytes = 256 * 1024

    private enum QueryKey {
        static let action = "action"
        static let token = "token"
        static let target = "target"
        static let template = "template"
    }

    public static func isWithinSizeLimit(_ rawURL: String) -> Bool {
        rawURL.utf8.count <= maxEncodedURLBytes
    }

    public static func isWithinSizeLimit(_ url: URL) -> Bool {
        isWithinSizeLimit(url.absoluteString)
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
            try validateTemplateID(templateID)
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

        try validateURLSize(url)
        return url
    }

    public static func decode(_ url: URL, expectedToken: String) throws -> KontextCommand {
        try validateURLSize(url)

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ActionURLCodecError.malformedURL
        }
        guard components.scheme == KontextConstants.urlScheme else {
            throw ActionURLCodecError.invalidScheme
        }
        guard components.host == KontextConstants.urlHost else {
            throw ActionURLCodecError.invalidHost
        }
        guard components.user == nil,
              components.percentEncodedUser == nil,
              components.password == nil,
              components.percentEncodedPassword == nil,
              components.port == nil,
              components.path.isEmpty,
              components.percentEncodedPath.isEmpty,
              components.fragment == nil,
              components.percentEncodedFragment == nil else {
            throw ActionURLCodecError.malformedURL
        }

        let queryItems = components.queryItems ?? []
        var hasAction = false
        var actionRaw: String?
        var hasToken = false
        var tokenValue: String?
        var hasTemplate = false
        var templateValue: String?
        var targetValues: [String] = []

        for item in queryItems {
            switch item.name {
            case QueryKey.action:
                guard !hasAction else {
                    throw ActionURLCodecError.duplicateParameter(QueryKey.action)
                }
                hasAction = true
                actionRaw = item.value
            case QueryKey.token:
                guard !hasToken else {
                    throw ActionURLCodecError.duplicateParameter(QueryKey.token)
                }
                hasToken = true
                tokenValue = item.value
            case QueryKey.template:
                guard !hasTemplate else {
                    throw ActionURLCodecError.duplicateParameter(QueryKey.template)
                }
                hasTemplate = true
                templateValue = item.value
            case QueryKey.target:
                targetValues.append(item.value ?? "")
            default:
                break
            }
        }

        guard let actionRaw, let action = ActionID(rawValue: actionRaw) else {
            throw ActionURLCodecError.invalidAction
        }

        let token = tokenValue ?? ""
        guard !token.isEmpty else {
            throw ActionURLCodecError.missingToken
        }
        guard !expectedToken.isEmpty, IPCTokenStore.constantTimeEquals(token, expectedToken) else {
            throw ActionURLCodecError.tokenMismatch
        }

        guard !targetValues.isEmpty else {
            throw ActionURLCodecError.missingTargets
        }

        var targets: [URL] = []
        targets.reserveCapacity(targetValues.count)
        for path in targetValues {
            try validateTargetPath(path)
            targets.append(URL(fileURLWithPath: path, isDirectory: false))
        }

        let templateID = (templateValue?.isEmpty == false) ? templateValue : nil
        if let templateID {
            try validateTemplateID(templateID)
        }

        return KontextCommand(action: action, targets: targets, templateID: templateID, token: token)
    }

    private static func validateURLSize(_ url: URL) throws {
        let byteCount = url.absoluteString.utf8.count
        guard byteCount <= maxEncodedURLBytes else {
            throw ActionURLCodecError.urlTooLarge(byteCount)
        }
    }

    private static func validateTargets(_ targets: [URL]) throws {
        guard !targets.isEmpty else {
            throw ActionURLCodecError.missingTargets
        }
        for target in targets {
            guard target.isFileURL else {
                throw ActionURLCodecError.invalidTarget
            }
            // Use `path(percentEncoded: false)` because `URL.path` rewrites NUL bytes to "%00".
            try validateTargetPath(target.path(percentEncoded: false))
        }
    }

    private static func validateTargetPath(_ path: String) throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw ActionURLCodecError.invalidTarget
        }
        if path.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
            throw ActionURLCodecError.pathTraversal
        }
    }

    private static func validateTemplateID(_ templateID: String) throws {
        guard !templateID.utf8.contains(0) else {
            throw ActionURLCodecError.invalidTemplate
        }
    }
}
