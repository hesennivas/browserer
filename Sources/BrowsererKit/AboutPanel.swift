import AppKit
import BrowsererCore

@MainActor
public enum AboutPanel {
    public static func show() {
        guard let version = AppVersion.display(infoDictionary: Bundle.main.infoDictionary) else {
            NSApp.orderFrontStandardAboutPanel(nil)
            return
        }

        // Suppress the separate parenthesized build number in the standard panel.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: version, .version: ""])
    }
}
