import AppKit
import Carbon
import Foundation
import KontextCore

func appLocalized(_ key: String, fallback: String) -> String {
    KontextLocalization.localized(key, bundle: .main, value: fallback)
}

final class EarlyURLInterceptor: NSObject, @unchecked Sendable {
    static let shared = EarlyURLInterceptor()

    private let lock = NSLock()
    private var bufferedURLs: [URL] = []
    private var observer: (@Sendable (URL) -> Void)?
    private var isInstalled = false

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

    var hasBufferedURLs: Bool {
        lock.withLock { !bufferedURLs.isEmpty }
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
