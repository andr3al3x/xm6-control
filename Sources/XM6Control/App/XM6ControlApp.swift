import AppKit
import XM6AppCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = HeadsetViewModel()
    // periphery:ignore - retains NSStatusItem controller for the lifetime of the app
    private var statusBarController: StatusBarController?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(viewModel: viewModel)
    }
}
