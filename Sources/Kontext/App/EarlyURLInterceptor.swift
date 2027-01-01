import AppKit
import Carbon
import Foundation
import KontextCore

final class EarlyURLInterceptor: NSObject, @unchecked Sendable {
    static let shared = EarlyURLInterceptor()

    private let lock = NSLock()
    private var bufferedURLs: [URL] = []
    private var observer: (@Sendable (URL) -> Void)?
    private var isInstalled = false
    private var getURLEventCount = 0

    func install() {
        let alreadyInstalled = lock.withLock {
            let previous = isInstalled
            isInstalled = true
            return previous
        }
        guard !alreadyInstalled else { return }

        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc func handleGetURL(
        _ event: NSAppleEventDescriptor,
        withReplyEvent reply: NSAppleEventDescriptor
    ) {
        _ = reply
        lock.withLock {
            getURLEventCount += 1
        }
        guard let value = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else {
            return
        }
        receiveRawURLString(value)
    }

    func receiveRawURLString(_ value: String) {
        guard ActionURLCodec.isWithinSizeLimit(value),
              let url = URL(string: value) else {
            return
        }
        receive(url)
    }

    func receive(_ url: URL) {
        guard ActionURLCodec.isWithinSizeLimit(url),
              url.scheme?.lowercased() == KontextConstants.urlScheme else {
            return
        }
        let callback: (@Sendable (URL) -> Void)? = lock.withLock {
            if let observer {
                return observer
            }
            bufferedURLs.append(url)
            return nil
        }
        callback?(url)
    }

    func installObserver(_ observer: @escaping @Sendable (URL) -> Void) -> [URL] {
        lock.withLock {
            let buffered = bufferedURLs
            bufferedURLs.removeAll()
            self.observer = observer
            return buffered
        }
    }

    func removeObserver() {
        lock.withLock {
            observer = nil
        }
    }

    var hasObserver: Bool {
        lock.withLock { observer != nil }
    }

    var hasBufferedURLs: Bool {
        lock.withLock { !bufferedURLs.isEmpty }
    }

    var hasReceivedGetURLEvent: Bool {
        lock.withLock { getURLEventCount > 0 }
    }

    var receivedGetURLEventCount: Int {
        lock.withLock { getURLEventCount }
    }

    func drainBufferedURLs() -> [URL] {
        lock.withLock {
            let buffered = bufferedURLs
            bufferedURLs.removeAll()
            return buffered
        }
    }
}

@MainActor
enum SecondaryLaunchHandler {
    static let defaultWaitDuration: TimeInterval = 0.35
    static let defaultPollInterval: TimeInterval = 0.02
    static let defaultMaxPendingEventsToDrain = 64

    static func handleSecondaryLaunch(
        interceptor: EarlyURLInterceptor = .shared,
        waitDuration: TimeInterval = defaultWaitDuration,
        pollInterval: TimeInterval = defaultPollInterval,
        maxPendingEventsToDrain: Int = defaultMaxPendingEventsToDrain,
        now: () -> Date = Date.init,
        pumpNextEvent: (_ until: Date) -> Bool,
        forwardURL: (URL) -> Void,
        activateRunningInstance: () -> Void
    ) {
        let deadline = now().addingTimeInterval(waitDuration)
        while !interceptor.hasReceivedGetURLEvent && !interceptor.hasBufferedURLs {
            let currentTime = now()
            let remaining = deadline.timeIntervalSince(currentTime)
            if remaining <= 0 {
                break
            }
            let sliceEnd = currentTime.addingTimeInterval(min(pollInterval, remaining))
            _ = pumpNextEvent(sliceEnd)
        }

        if interceptor.hasReceivedGetURLEvent || interceptor.hasBufferedURLs {
            var drainedEvents = 0
            while drainedEvents < maxPendingEventsToDrain {
                let previousGetURLCount = interceptor.receivedGetURLEventCount
                let dispatchedEvent = pumpNextEvent(.distantPast)
                let receivedAdditionalGetURL = interceptor.receivedGetURLEventCount > previousGetURLCount
                guard dispatchedEvent || receivedAdditionalGetURL else {
                    break
                }
                drainedEvents += 1
            }
        }

        let bufferedURLs = interceptor.drainBufferedURLs()
        if !bufferedURLs.isEmpty {
            for url in bufferedURLs {
                forwardURL(url)
            }
        } else if !interceptor.hasReceivedGetURLEvent {
            activateRunningInstance()
        }
    }
}
