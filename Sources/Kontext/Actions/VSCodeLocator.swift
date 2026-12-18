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

struct VSCodeLocator: VSCodeLocating, Sendable {
    static let fallbackApplicationURL = VSCodeDiscovery.defaultFallbackApplicationURL

    private let discovery: VSCodeDiscovery

    init(discovery: VSCodeDiscovery = VSCodeDiscovery()) {
        self.discovery = discovery
    }

    func locateVSCode() -> URL? {
        discovery.locateApplication()
    }
}
