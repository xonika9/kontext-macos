import Foundation
import XCTest
@testable import Kontext

extension XCTestCase {
    func makeTempDirectory(prefix: String = "KontextTests") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }
}

struct FakeVSCodeLocator: VSCodeLocating {
    let url: URL?

    func locateVSCode() -> URL? {
        url
    }
}

@MainActor
final class UpdateCheckerSpy: UpdateChecking {
    var canCheckForUpdates = true
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}
