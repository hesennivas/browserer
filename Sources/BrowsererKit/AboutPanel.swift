import AppKit

@MainActor
public enum AboutPanel {
    public static func show() {
        let info = Bundle.main.infoDictionary
        guard let base = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String else {
            NSApp.orderFrontStandardAboutPanel(nil)
            return
        }

        // Suppress the separate parenthesized build number in the standard panel.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: "\(base)-\(build)", .version: ""])
    }
}
