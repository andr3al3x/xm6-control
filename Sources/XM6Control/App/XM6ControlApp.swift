import AppKit
import XM6AppCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var viewModel = HeadsetViewModel()
    // periphery:ignore - retains NSStatusItem controller for the lifetime of the app
    private var statusBarController: StatusBarController?

    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--probe") {
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in
                await ProtocolProbeRunner.runAndExit()
            }
            app.run()
            return
        }

        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        // `NSApplication.delegate` is weak.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(viewModel: viewModel)
    }
}
