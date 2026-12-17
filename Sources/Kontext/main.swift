import AppKit
import Darwin
import Foundation
import KontextCore

// Register the URL handler before claiming the session so a cold-start URL is
// never dropped while the application is still setting up.
let earlyURLInterceptor = EarlyURLInterceptor.shared
earlyURLInterceptor.install()

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    // Initialize the application so LaunchServices can check in and deliver
    // any kAEGetURL event that launched this copy, then wait briefly for it
    // and hand whatever arrived to the running owner.
    _ = NSApplication.shared
    let deadline = Date().addingTimeInterval(0.35)
    while !earlyURLInterceptor.hasBufferedURLs {
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            break
        }
        RunLoop.current.run(until: Date().addingTimeInterval(min(0.02, remaining)))
    }
    for url in earlyURLInterceptor.drainBufferedURLs() {
        SingleInstanceGate.shared.forwardURLToPrimary(url)
    }
    exit(EXIT_SUCCESS)

case .failed:
    exit(EXIT_FAILURE)

case .primary:
    KontextApp.main()
}
