import AppKit

/// How the picker's Liquid Glass (macOS 26 and later) follows the light or dark theme, for the picker
/// itself and its previews in Settings.
public enum PickerGlass {
    /// Untinted glass takes most of its brightness from what is behind it: over a dark window it is
    /// mid-gray in the light theme too, where dark text gets hard to read. This keeps it light in the
    /// light theme and dark in the dark one, and still see-through.
    public static let tint = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.12, alpha: 0.4)
            : NSColor(white: 1, alpha: 0.4)
    }
}
