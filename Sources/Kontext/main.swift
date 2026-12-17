import Darwin
import Foundation
import KontextCore

// Register the URL handler before claiming the session so a cold-start URL is
// never dropped while the application is still setting up.
let earlyURLInterceptor = EarlyURLInterceptor.shared
earlyURLInterceptor.install()

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    // A copy that is giving up the session may still receive the URL that
    // launched it; wait briefly, then hand any captured URL to the owner.
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    for url in earlyURLInterceptor.drainBufferedURLs() {
        SingleInstanceGate.shared.forwardURLToPrimary(url)
    }
    exit(EXIT_SUCCESS)

case .failed:
    exit(EXIT_FAILURE)

case .primary:
    KontextApp.main()
}
