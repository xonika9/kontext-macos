import Darwin
import Foundation
import XCTest
@testable import KontextCore

final class KontextConstantsTests: XCTestCase {
    func testRealHomeDirectoryURLIsConsistentUnderConcurrentLookups() {
        let results = LockedTestState<[URL]>([])
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            let url = KontextConstants.realHomeDirectoryURL()
            results.withLock { $0.append(url) }
        }
        let urls = results.value
        XCTAssertEqual(urls.count, 64)
        XCTAssertEqual(Set(urls.map(\.path)).count, 1)
        XCTAssertTrue(urls[0].path.hasPrefix("/"))
    }
}
