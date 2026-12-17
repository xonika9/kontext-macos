import Foundation

public enum MenuKind: String, Codable, Sendable, Hashable, CaseIterable {
    case items
    case container
    case toolbar
    case sidebar
}

public enum SelectionResolver {
    public static func resolveTargets(
        menuKind: MenuKind,
        selectedItemURLs: [URL],
        targetedURL: URL?
    ) -> [URL] {
        switch menuKind {
        case .sidebar:
            return []
        case .items:
            if !selectedItemURLs.isEmpty {
                return selectedItemURLs
            }
            if let targetedURL {
                return [targetedURL]
            }
            return []
        case .container, .toolbar:
            if let targetedURL {
                return [targetedURL]
            }
            return []
        }
    }

    public static func formatPathsForClipboard(_ urls: [URL]) -> String {
        urls.map(\.path).joined(separator: "\n")
    }

    public static func resolveCreationDirectory(
        menuKind: MenuKind,
        selectedItemURLs: [URL],
        targetedURL: URL?,
        isDirectory: (URL) -> Bool = SelectionResolver.defaultIsDirectory
    ) -> URL? {
        switch menuKind {
        case .sidebar:
            return nil
        case .items:
            guard let first = selectedItemURLs.first else {
                return targetedURL
            }
            return isDirectory(first) ? first : first.deletingLastPathComponent()
        case .container, .toolbar:
            return targetedURL
        }
    }

    public static func defaultIsDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}
