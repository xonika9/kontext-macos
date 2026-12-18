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

    func makeSizedKontextURL(
        byteCount: Int,
        token: String = String(repeating: "a1b2c3d4", count: 8)
    ) -> URL {
        let prefix = "kontext://run?action=copyPath&token=\(token)&target=%2F"
        let paddingCount = byteCount - prefix.utf8.count
        precondition(paddingCount >= 0, "byteCount must be at least \(prefix.utf8.count)")
        let urlString = prefix + String(repeating: "a", count: paddingCount)
        let url = URL(string: urlString)!
        XCTAssertEqual(url.absoluteString.utf8.count, byteCount)
        return url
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
