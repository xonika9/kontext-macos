import AppKit
import Darwin
import Foundation

let earlyURLInterceptor = EarlyURLInterceptor.shared
earlyURLInterceptor.install()

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    // Initialize the application so LaunchServices can check in and deliver
    // any kAEGetURL event that launched this copy, then wait briefly for it
    // and hand whatever arrived to the running owner.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let deadline = Date().addingTimeInterval(0.35)
    while !earlyURLInterceptor.hasBufferedURLs {
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            break
        }
        if let event = app.nextEvent(
            matching: .any,
            until: Date().addingTimeInterval(min(0.02, remaining)),
            inMode: .default,
            dequeue: true
        ) {
            app.sendEvent(event)
        }
    }
    for url in earlyURLInterceptor.drainBufferedURLs() {
        SingleInstanceGate.shared.forwardURLToPrimary(url)
    }
    exit(EXIT_SUCCESS)

case .failed:
    fputs("Kontext could not access its application support directory.\n", stderr)
    if ProcessInfo.processInfo.environment["KONTEXT_SMOKE_SKIP_REGISTRATION"] != "1" {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = appLocalized(
            "startup.lockError.title",
            fallback: "Couldn't launch Kontext"
        )
        alert.informativeText = appLocalized(
            "startup.lockError.message",
            fallback: "Kontext couldn't access its support folder. Check permissions for your Application Support folder and try launching again."
        )
        alert.runModal()
    }
    exit(EXIT_FAILURE)

case .primary:
    KontextApp.main()
}
