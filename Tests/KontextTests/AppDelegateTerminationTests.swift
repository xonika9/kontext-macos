import AppKit
import KontextCore
import XCTest
@testable import Kontext

@MainActor
final class AppDelegateTerminationTests: XCTestCase {
    func testTerminationProceedsImmediatelyWithoutRunningCommands() throws {
        let delegate = try makeIsolatedAppDelegate(
            replyToTermination: { _ in XCTFail("Immediate termination needs no deferred reply") }
        )

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
    }

    func testTerminationWaitsForTemplateCopyToFinish() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let replied = expectation(description: "Termination reply")
        var replies: [Bool] = []
        let delegate = try makeDelegate(for: copy, gracePeriod: 30) {
            replies.append($0)
            replied.fulfill()
        }

        XCTAssertNotNil(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertLessThan(try Data(contentsOf: copy.createdFileURL).count, copy.contents.count)
        XCTAssertEqual(replies, [])

        copy.resume()
        await fulfillment(of: [replied], timeout: 5)

        XCTAssertEqual(replies, [true])
        XCTAssertEqual(try Data(contentsOf: copy.createdFileURL), copy.contents)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
    }

    func testTerminationProceedsAfterGracePeriodWhenCommandIsStuck() async throws {
        let copy = try PausedTemplateCopy(root: makeTempDirectory())
        let replied = expectation(description: "Termination reply")
        var replies: [Bool] = []
        let delegate = try makeDelegate(for: copy, gracePeriod: 0.05) {
            replies.append($0)
            replied.fulfill()
        }

        XCTAssertNotNil(delegate.handleIncomingURL(try copy.commandURL()))
        await fulfillment(of: [copy.paused], timeout: 5)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        await fulfillment(of: [replied], timeout: 5)
        XCTAssertEqual(replies, [true])
        XCTAssertLessThan(
            try Data(contentsOf: copy.createdFileURL).count,
            copy.contents.count,
            "The reply must come from the grace period, not from the finished copy"
        )

        copy.resume()
        await delegate.waitForIncomingURLCommands()
        await Task.yield()
        XCTAssertEqual(replies, [true], "A late completion must not reply twice")
    }

    private func makeDelegate(
        for copy: PausedTemplateCopy,
        gracePeriod: TimeInterval,
        reply: @escaping @MainActor (Bool) -> Void
    ) throws -> AppDelegate {
        let token = copy.token
        return try makeIsolatedAppDelegate(
            root: copy.root,
            executor: copy.makeExecutor(),
            tokenReader: { token },
            terminationGracePeriod: gracePeriod,
            replyToTermination: reply
        )
    }
}

/// Copies a multi-chunk custom template and blocks before writing the second chunk.
@MainActor
private final class PausedTemplateCopy {
    let root: URL
    let token = String(repeating: "a1b2c3d4", count: 8)
    let contents = Data(repeating: 0x61, count: 3 * 64 * 1024)
    let paused = XCTestExpectation(description: "Copy paused before the second chunk")

    private let gate = DispatchSemaphore(value: 0)
    private let templatesURL: URL
    private let destinationURL: URL

    var createdFileURL: URL {
        destinationURL.appendingPathComponent("Large.txt")
    }

    init(root: URL) throws {
        self.root = root
        templatesURL = root.appendingPathComponent("Templates", isDirectory: true)
        destinationURL = root.appendingPathComponent("Destination", isDirectory: true)
        for directory in [templatesURL, destinationURL] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try contents.write(to: templatesURL.appendingPathComponent("Large.txt"))
    }

    func makeExecutor() -> ActionExecutor {
        let writeCount = LockedTestState(0)
        let paused = self.paused
        let gate = self.gate
        return ActionExecutor(
            vsCodeLocator: FakeVSCodeLocator(url: nil),
            launcher: FakeAppLauncher(),
            fileRevealer: FakeFileRevealer(),
            templatesDirectoryURL: templatesURL,
            writeChunk: { descriptor, buffer, count in
                let call = writeCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if call == 2 {
                    paused.fulfill()
                    // Bounded so a failed assertion cannot hang the test run.
                    _ = gate.wait(timeout: .now() + 10)
                }
                return Darwin.write(descriptor, buffer, count)
            }
        )
    }

    func commandURL() throws -> URL {
        try ActionURLCodec.encode(
            KontextCommand(
                action: .createFile,
                targets: [destinationURL],
                templateID: "custom:Large.txt",
                token: token
            )
        )
    }

    func resume() {
        gate.signal()
    }
}
