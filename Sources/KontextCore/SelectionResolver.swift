import Darwin
import Foundation

public enum MenuKind: String, Codable, Sendable, Hashable, CaseIterable {
    case items
    case container
    case toolbar
    case sidebar
}

public enum SelectionResolver {
    public enum TargetKind: Equatable, Sendable {
        case file
        case directory
        case unknown
    }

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
                return validFileURLs(selectedItemURLs)
            }
            return validFileURL(targetedURL).map { [$0] } ?? []
        case .container, .toolbar:
            return validFileURL(targetedURL).map { [$0] } ?? []
        }
    }

    public static func formatPathsForClipboard(_ urls: [URL]) -> String {
        urls.map(\.path).joined(separator: "\n")
    }

    public static func resolveCreationDirectory(
        menuKind: MenuKind,
        selectedItemURLs: [URL],
        targetedURL: URL?,
        targetKind: (URL) -> TargetKind = SelectionResolver.defaultTargetKind
    ) -> URL? {
        switch menuKind {
        case .sidebar:
            return nil
        case .items:
            guard let first = selectedItemURLs.first else {
                return validFileURL(targetedURL)
            }
            guard selectedItemURLs.allSatisfy(isLocalFileURL) else {
                return nil
            }
            switch targetKind(first) {
            case .directory:
                return first
            case .file:
                return first.deletingLastPathComponent()
            case .unknown:
                return nil
            }
        case .container, .toolbar:
            return validFileURL(targetedURL)
        }
    }

    public static func defaultTargetKind(_ url: URL) -> TargetKind {
        guard isLocalFileURL(url) else {
            return .unknown
        }

        var fileStatus = stat()
        let outcome: (result: Int32, errorCode: Int32) = url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else {
                return (-1, EINVAL)
            }
            if stat(pointer, &fileStatus) == 0 {
                return (0, 0)
            }
            return (-1, errno)
        }

        if outcome.result == 0 {
            switch fileStatus.st_mode & S_IFMT {
            case S_IFDIR:
                return .directory
            case S_IFREG:
                return .file
            default:
                return .unknown
            }
        }

        // In the sandboxed Finder Sync extension, stat() can fail with EPERM/EACCES
        // on normal Finder folders outside the container; preserve explicit folder
        // URLs so the unsandboxed host can still verify and create the file, while
        // never mistaking a refused read for a confirmed regular file.
        if (outcome.errorCode == EACCES || outcome.errorCode == EPERM) && url.hasDirectoryPath {
            return .directory
        }
        return .unknown
    }

    private static func isLocalFileURL(_ url: URL) -> Bool {
        url.isFileURL && url.path.hasPrefix("/")
    }

    private static func validFileURL(_ url: URL?) -> URL? {
        guard let url, isLocalFileURL(url) else {
            return nil
        }
        return url
    }

    private static func validFileURLs(_ urls: [URL]) -> [URL] {
        guard !urls.isEmpty, urls.allSatisfy(isLocalFileURL) else {
            return []
        }
        return urls
    }
}
