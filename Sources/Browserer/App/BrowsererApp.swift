import AppKit

@main
enum BrowsererApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Menu bar agent: no Dock icon, never steals activation on summon (LSUIElement also set in Info.plist).
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
