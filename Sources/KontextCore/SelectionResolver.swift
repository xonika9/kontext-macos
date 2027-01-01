import Darwin
import Foundation
import UniformTypeIdentifiers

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
            guard (fileStatus.st_mode & S_IFMT) == S_IFDIR else {
                return .file
            }
            return isPackageOnDisk(url) ? .file : .directory
        }

        // Finder can supply URLs outside the sandbox. The host verifies the destination.
        if outcome.errorCode == EACCES || outcome.errorCode == EPERM {
            if isPackageOnDisk(url) || hasDeclaredPackageExtension(url) {
                return .file
            }
            return url.hasDirectoryPath ? .directory : .file
        }
        return .unknown
    }

    private static func isPackageOnDisk(_ url: URL) -> Bool {
        if hasPackageMetadata(url) {
            return true
        }
        let resolvedURL = url.resolvingSymlinksInPath()
        if resolvedURL.path != url.path, hasPackageMetadata(resolvedURL) {
            return true
        }
        return false
    }

    private static func hasDeclaredPackageExtension(_ url: URL) -> Bool {
        let pathExtension = url.pathExtension
        guard !pathExtension.isEmpty,
              let contentType = UTType(filenameExtension: pathExtension, conformingTo: .package) else {
            return false
        }
        return contentType.isDeclared
    }

    private static func hasPackageMetadata(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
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
