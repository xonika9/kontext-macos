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
        XCTAssertFalse(bufferingInterceptor.hasReceivedGetURLEvent)
        bufferingInterceptor.handleGetURL(
            makeGetURLEvent(urlString: exactURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(bufferingInterceptor.hasReceivedGetURLEvent)
        XCTAssertTrue(bufferingInterceptor.hasBufferedURLs)
        XCTAssertEqual(bufferingInterceptor.drainBufferedURLs(), [exactURL])

        let observingInterceptor = EarlyURLInterceptor()
        let recorder = LockedTestState<[URL]>([])
        let drained = observingInterceptor.installObserver { url in
            recorder.withLock { $0.append(url) }
        }
        XCTAssertTrue(drained.isEmpty)

        observingInterceptor.handleGetURL(
            makeGetURLEvent(urlString: exactURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertEqual(recorder.value, [exactURL])
    }

    func testEarlyURLInterceptorRejectsOversizedRawAppleEventAndURLBeforeBuffering() {
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)
        let interceptor = EarlyURLInterceptor()
        let recorder = LockedTestState<[URL]>([])

        interceptor.handleGetURL(
            makeGetURLEvent(urlString: oversizedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        interceptor.receive(oversizedURL)
        interceptor.receiveRawURLString(
            "kontext://run?action=copyPath&target=/" + String(repeating: "ж", count: ActionURLCodec.maxEncodedURLBytes / 2)
        )

        XCTAssertTrue(interceptor.hasReceivedGetURLEvent)
        XCTAssertFalse(interceptor.hasBufferedURLs)
        XCTAssertTrue(interceptor.drainBufferedURLs().isEmpty)

        let drained = interceptor.installObserver { url in
            recorder.withLock { $0.append(url) }
        }
        XCTAssertTrue(drained.isEmpty)

        interceptor.handleGetURL(
            makeGetURLEvent(urlString: oversizedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        interceptor.receive(oversizedURL)
        XCTAssertTrue(recorder.value.isEmpty)
    }

    func testEarlyURLInterceptorRecordsRejectedGetURLEventsForSizeSchemeAndMissingDescriptor() {
        let oversizedURL = makeSizedKontextURL(byteCount: ActionURLCodec.maxEncodedURLBytes + 1)
        let oversizedInterceptor = EarlyURLInterceptor()
        XCTAssertFalse(oversizedInterceptor.hasReceivedGetURLEvent)
        oversizedInterceptor.handleGetURL(
            makeGetURLEvent(urlString: oversizedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(oversizedInterceptor.hasReceivedGetURLEvent)
        XCTAssertEqual(oversizedInterceptor.receivedGetURLEventCount, 1)
        XCTAssertFalse(oversizedInterceptor.hasBufferedURLs)
        XCTAssertTrue(oversizedInterceptor.drainBufferedURLs().isEmpty)

        let foreignSchemeInterceptor = EarlyURLInterceptor()
        foreignSchemeInterceptor.handleGetURL(
            makeGetURLEvent(urlString: "https://example.com/kontext"),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(foreignSchemeInterceptor.hasReceivedGetURLEvent)
        XCTAssertEqual(foreignSchemeInterceptor.receivedGetURLEventCount, 1)
        XCTAssertFalse(foreignSchemeInterceptor.hasBufferedURLs)
        XCTAssertTrue(foreignSchemeInterceptor.drainBufferedURLs().isEmpty)

        let missingDescriptorInterceptor = EarlyURLInterceptor()
        let emptyEvent = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kInternetEventClass),
            eventID: AEEventID(kAEGetURL),
            targetDescriptor: NSAppleEventDescriptor.null(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        missingDescriptorInterceptor.handleGetURL(
            emptyEvent,
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(missingDescriptorInterceptor.hasReceivedGetURLEvent)
        XCTAssertEqual(missingDescriptorInterceptor.receivedGetURLEventCount, 1)
        XCTAssertFalse(missingDescriptorInterceptor.hasBufferedURLs)
        XCTAssertTrue(missingDescriptorInterceptor.drainBufferedURLs().isEmpty)

        let uppercasedURL = URL(string: "KONTEXT://run?action=copyPath&token=abc&target=%2Ftmp")!
        let caseInsensitiveInterceptor = EarlyURLInterceptor()
        caseInsensitiveInterceptor.handleGetURL(
            makeGetURLEvent(urlString: uppercasedURL.absoluteString),
            withReplyEvent: NSAppleEventDescriptor.null()
        )
        XCTAssertTrue(caseInsensitiveInterceptor.hasReceivedGetURLEvent)
        XCTAssertEqual(caseInsensitiveInterceptor.drainBufferedURLs(), [uppercasedURL])
    }

    @MainActor
    func testAppDelegateRejectsOversizedURLBeforeReadingIPCTokenAndAcceptsExactLimit() throws {
        let tempDir = try makeTempDirectory(prefix: "kontext-incoming-url")
        let token = String(repeating: "a1b2c3d4", count: 8)
        var tokenReadCount = 0

        let delegate = try makeIsolatedAppDelegate(
            root: tempDir,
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
