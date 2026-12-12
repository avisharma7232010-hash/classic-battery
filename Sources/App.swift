import AppKit

@main
@MainActor
enum ClassicBatteryApp {
    private static var delegate: AppDelegate?

    static func main() {
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--render-preview") {
            let folder = i + 1 < arguments.count ? arguments[i + 1] : FileManager.default.currentDirectoryPath
            PreviewRenderer.run(outputFolder: folder)
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = StatusItemController()
    }
}
