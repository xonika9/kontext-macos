import AppKit
import Carbon
import Foundation
import KontextCore

/// Captures `kontext://` URLs delivered through Apple Events before the
/// application has finished launching. The instance that owns the session
/// attaches an observer and processes any buffered URLs; a short-lived
/// secondary copy drains the buffer and forwards what it received to the
/// running copy before exiting.
final class EarlyURLInterceptor: NSObject, @unchecked Sendable {
    static let shared = EarlyURLInterceptor()

    private let lock = NSLock()
    private var bufferedURLs: [URL] = []
    private var observer: (@Sendable (URL) -> Void)?
    private var isInstalled = false

    func install() {
        lock.lock()
        let alreadyInstalled = isInstalled
        isInstalled = true
        lock.unlock()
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
        guard let value = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: value) else {
            return
        }
        receive(url)
    }

    func receive(_ url: URL) {
        guard url.scheme?.lowercased() == KontextConstants.urlScheme else {
            return
        }
        let callback: (@Sendable (URL) -> Void)?
        lock.lock()
        if let observer {
            callback = observer
        } else {
            bufferedURLs.append(url)
            callback = nil
        }
        lock.unlock()
        callback?(url)
    }

    /// Attaches the session owner's handler and returns any URLs captured before it was ready.
    func installObserver(_ observer: @escaping @Sendable (URL) -> Void) -> [URL] {
        lock.lock()
        let buffered = bufferedURLs
        bufferedURLs.removeAll()
        self.observer = observer
        lock.unlock()
        return buffered
    }

    var hasBufferedURLs: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !bufferedURLs.isEmpty
    }

    func drainBufferedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        let buffered = bufferedURLs
        bufferedURLs.removeAll()
        return buffered
    }
}

@MainActor
enum KontextApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
