import AppKit
import BrowsererCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // URL interception must be installed here, before launch finishes,
        // so the URL that cold-launched the app is not missed.
    }

    func applicationDidFinishLaunching(_ notification: Notification) {}
}
