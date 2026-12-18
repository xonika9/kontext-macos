import AppKit
import Foundation
import KontextCore

protocol VSCodeLocating: Sendable {
    func locateVSCode() -> URL?
    var isInstalled: Bool { get }
}

extension VSCodeLocating {
    var isInstalled: Bool {
        locateVSCode() != nil
    }
}

struct VSCodeLocator: VSCodeLocating, @unchecked Sendable {
    static let fallbackApplicationURL = URL(
        fileURLWithPath: KontextConstants.vsCodeFallbackApplicationPath,
        isDirectory: true
    )

    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func locateVSCode() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: KontextConstants.vsCodeBundleIdentifier
        ) {
            return url
        }
        return fileManager.fileExists(atPath: Self.fallbackApplicationURL.path)
            ? Self.fallbackApplicationURL
            : nil
    }
}
