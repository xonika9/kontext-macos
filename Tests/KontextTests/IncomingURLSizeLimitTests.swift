import AppKit
import Carbon
import Foundation
import XCTest
@testable import Kontext
@testable import KontextCore

final class IncomingURLSizeLimitTests: XCTestCase {
    func testEarlyURLInterceptorAcceptsExact256KiBAppleEventAndBuffersOrDelivers() throws {
        let exactURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes)

        let bufferingInterceptor = EarlyURLInterceptor()
        bufferingInterceptor.handleGetURL(
            makeGetURLEvent(urlString: exactURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(bufferingInterceptor.hasBufferedURLs)
        XCTAssertEqual(bufferingInterceptor.drainBufferedURLs(), [exactURL])

        let observingInterceptor = EarlyURLInterceptor()
        let recorder = DeliveredURLRecorder()
        let drained = observingInterceptor.installObserver { url in
            recorder.append(url)
        }
        XCTAssertTrue(drained.isEmpty)

        observingInterceptor.handleGetURL(
            makeGetURLEvent(urlString: exactURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertEqual(recorder.urls, [exactURL])
    }

    func testEarlyURLInterceptorRejectsOversizedRawAppleEventAndURLBeforeBuffering() {
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)
        let interceptor = EarlyURLInterceptor()
        let recorder = DeliveredURLRecorder()

        interceptor.handleGetURL(
            makeGetURLEvent(urlString: oversizedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        interceptor.receive(oversizedURL)
        interceptor.receiveRawURLString(
            "kontext://run?action=copyPath&target=/" + String(repeating: "ж", count: ActionURLCodec.maxEncodedURLBytes / 2)
        )

        XCTAssertFalse(interceptor.hasBufferedURLs)
        XCTAssertTrue(interceptor.drainBufferedURLs().isEmpty)

        let drained = interceptor.installObserver { url in
            recorder.append(url)
        }
        XCTAssertTrue(drained.isEmpty)

        interceptor.handleGetURL(
            makeGetURLEvent(urlString: oversizedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        interceptor.receive(oversizedURL)
        XCTAssertTrue(recorder.urls.isEmpty)
    }

    @MainActor
    func testAppDelegateRejectsOversizedURLBeforeReadingIPCTokenAndAcceptsExactLimit() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-incoming-url")
        let token = String(repeating: "a1b2c3d4", count: 8)
        var tokenReadCount = 0

        let delegate = AppDelegate(
            tokenStore: IPCTokenStore(fileURL: tempDir.appendingPathComponent("ipc.token")),
            configStore: KontextConfigStore(fileURL: tempDir.appendingPathComponent("config.json")),
            extensionManager: FinderExtensionManager(),
            loginItem: LoginItemController(),
            updates: UpdateViewModel(),
            executor: ActionExecutor(
                templatesDirectoryURL: tempDir.appendingPathComponent("Templates", isDirectory: true)
            ),
            earlyURLInterceptor: EarlyURLInterceptor(),
            tokenReader: {
                tokenReadCount += 1
                return token
            }
        )

        let oversizedURL = makeSizedKontextURL(
            byteCount: ActionURLCodec.maxEncodedURLBytes + 1,
            token: token
        )
        delegate.handleIncomingURL(oversizedURL)
        XCTAssertEqual(
            tokenReadCount,
            0,
            "Oversized incoming URLs must be rejected before reading ipc.token"
        )

        let exactURL = makeSizedKontextURL(
            byteCount: ActionURLCodec.maxEncodedURLBytes,
            token: token
        )
        delegate.handleIncomingURL(exactURL)
        XCTAssertEqual(
            tokenReadCount,
            1,
            "Incoming URLs at the exact 256 KiB limit must proceed to token verification"
        )
    }

    private func makeGetURLEvent(urlString: String) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kInternetEventClass),
            eventID: AEEventID(kAEGetURL),
            targetDescriptor: NSAppleEventDescriptor.null(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(
            NSAppleEventDescriptor(string: urlString),
            forKeyword: AEKeyword(keyDirectObject)
        )
        return event
    }
}

private final class DeliveredURLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []

    func append(_ url: URL) {
        lock.withLock {
            recorded.append(url)
        }
    }

    var urls: [URL] {
        lock.withLock { recorded }
    }
}
