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
    SecondaryLaunchHandler.handleSecondaryLaunch(
        interceptor: earlyURLInterceptor,
        pumpNextEvent: { until in
            guard let event = app.nextEvent(
                matching: .any,
                until: until,
                inMode: .default,
                dequeue: true
            ) else {
                return false
            }
            app.sendEvent(event)
            return true
        },
        forwardURL: { url in
            SingleInstanceGate.shared.forwardURLToPrimary(url)
        },
        activateRunningInstance: {
            SingleInstanceGate.shared.requestActivationOfRunningInstance()
        }
    )
    exit(EXIT_SUCCESS)

case .failed:
    fputs("Kontext could not access its application support directory.\n", stderr)
    if ProcessInfo.processInfo.environment[FinderExtensionManager.smokeSkipRegistrationEnvironmentKey] != "1" {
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
            fallback: "The data folder isn't accessible. Check its permissions and free disk space, then open Kontext again."
        )
        alert.runModal()
    }
    exit(EXIT_FAILURE)

case .primary:
    KontextApp.main()
}
