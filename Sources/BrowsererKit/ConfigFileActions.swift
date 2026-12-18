import AppKit

/// Opening and revealing config.toml, from the menu bar and from Settings.
@MainActor
public enum ConfigFileActions {
    private static let textEditURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")

    /// Opens the file in its default editor (TextEdit when no app claims `.toml`). Returns an error
    /// message when there is nothing to open.
    @discardableResult
    public static func open(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "\(abbreviated(url)) does not exist yet."
        }
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open([url], withApplicationAt: textEditURL, configuration: NSWorkspace.OpenConfiguration())
        }
        return nil
    }

    /// Shows the file (or, before it exists, its folder) in Finder.
    @discardableResult
    public static func reveal(_ url: URL) -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return nil
        }
        let folder = url.deletingLastPathComponent()
        if fm.fileExists(atPath: folder.path) {
            NSWorkspace.shared.open(folder)
            return nil
        }
        return "\(abbreviated(url)) does not exist yet."
    }

    public static func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
