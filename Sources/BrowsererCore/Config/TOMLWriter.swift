import Foundation

/// Canonical TOML 1.0 serializer for `AppConfig` and rule fragments.
public enum TOMLWriter {
    /// Commented default file written when `config.toml` does not exist yet.
    public static func defaultTemplate() -> String {
        """
        # browserer configuration
        # Changes are reloaded automatically when saved.

        # [general]
        # picker_style = "list"             # "list", or "donut": move toward a browser, no click
        # picker_position = "cursor"        # where the list appears: "cursor" or "center"
        # show_menu_bar_icon = true         # show the menu bar status item
        # strip_tracking_params = true      # strip utm_*, fbclid, gclid, etc. and unwrap redirects
        # unshorten_links = true            # expand short links in the picker without delaying it
        # launch_at_login = false           # start browserer automatically at login
        # force_picker_modifier = "option"  # "option", "shift", "control", "command", "fn", or "none"
        # native_app_handoff = true         # hand off Zoom, Figma, Linear, Spotify and Slack links to native apps

        # [updates]
        # check_automatically = true        # look for a new version once a day
        # install_automatically = false     # download updates and install them while browserer is idle

        # [hotkeys]
        # Single-key picker shortcuts keyed by target id (bundle id or bundle::profile).
        # "com.apple.Safari" = "s"
        # "com.google.Chrome::Default" = "c"

        # [targets]
        # order = []                        # preferred target order in the picker
        # hidden = []                       # targets hidden from the picker (rules may still route to them)
        # only_selected = false             # list only the selected targets (the donut always does)
        # selected = []                     # targets selected for the picker
        # app_folders = []                  # extra folders scanned for apps (~ is expanded)
        # browser_profiles = false          # list each Chrome/Firefox profile (allow in Files & Folders)

        # [[rules]]
        # name = "Example -> Safari"
        # source_app = "com.tinyspeck.slackmacgap"
        # host = "*.example.com"
        # path_prefix = "/docs/"
        # target = "com.apple.Safari"
        """
    }

    /// Serializes `config` in canonical order: `[general]`, `[updates]`, `[hotkeys]`, `[targets]`, then `[[rules]]`.
    public static func write(_ config: AppConfig) -> String {
        var lines: [String] = []
        lines.append("# browserer configuration")
        lines.append("")

        // [general]
        lines.append("[general]")
        lines.append("picker_style = \(quoteString(config.general.pickerStyle.rawValue))")
        lines.append("picker_position = \(quoteString(config.general.pickerPosition.rawValue))")
        lines.append("show_menu_bar_icon = \(config.general.showMenuBarIcon ? "true" : "false")")
        lines.append("strip_tracking_params = \(config.general.stripTrackingParams ? "true" : "false")")
        lines.append("unshorten_links = \(config.general.unshortenLinks ? "true" : "false")")
        lines.append("launch_at_login = \(config.general.launchAtLogin ? "true" : "false")")
        lines.append("force_picker_modifier = \(quoteString(config.general.forcePickerModifier?.rawValue ?? "none"))")
        lines.append("native_app_handoff = \(config.general.nativeAppHandoff ? "true" : "false")")

        // [updates]
        lines.append("")
        lines.append("[updates]")
        lines.append("check_automatically = \(config.updates.checkAutomatically ? "true" : "false")")
        lines.append("install_automatically = \(config.updates.installAutomatically ? "true" : "false")")

        // [hotkeys]
        lines.append("")
        lines.append("[hotkeys]")
        for key in config.hotkeys.keys.sorted() {
            if let value = config.hotkeys[key] {
                lines.append("\(formatKey(key)) = \(quoteString(value))")
            }
        }

        // [targets]
        lines.append("")
        lines.append("[targets]")
        lines.append("order = \(formatStringArray(config.targets.order.map(\.rawValue)))")
        lines.append("hidden = \(formatStringArray(config.targets.hidden.map(\.rawValue)))")
        lines.append("only_selected = \(config.targets.onlySelected ? "true" : "false")")
        lines.append("selected = \(formatStringArray(config.targets.selected.map(\.rawValue)))")
        lines.append("app_folders = \(formatStringArray(config.targets.appFolders))")
        lines.append("browser_profiles = \(config.targets.browserProfiles ? "true" : "false")")

        // [[rules]]
        for rule in config.rules {
            lines.append("")
            lines.append(formatRuleBlock(rule))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Serializes a single `[[rules]]` entry without a trailing newline.
    public static func formatRuleBlock(_ rule: RoutingRule) -> String {
        var lines: [String] = ["[[rules]]"]
        lines.append("name = \(quoteString(rule.name))")
        if let sourceApp = rule.sourceApp {
            lines.append("source_app = \(quoteString(sourceApp))")
        }
        if let host = rule.host {
            lines.append("host = \(quoteString(host))")
        }
        if let pathPrefix = rule.pathPrefix {
            lines.append("path_prefix = \(quoteString(pathPrefix))")
        }
        lines.append("target = \(quoteString(rule.target.rawValue))")
        return lines.joined(separator: "\n")
    }

    /// Formats a TOML key, using a bare key when valid or a quoted basic string otherwise.
    public static func formatKey(_ key: String) -> String {
        if !key.isEmpty, key.unicodeScalars.allSatisfy(isBareKeyScalar) {
            return key
        }
        return quoteString(key)
    }

    /// Formats a TOML basic string with required escaping.
    public static func quoteString(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\u{0C}": out += "\\f"
            case "\r": out += "\\r"
            default:
                let v = scalar.value
                if v < 0x20 || v == 0x7F {
                    out += String(format: "\\u%04X", v)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    private static func formatStringArray(_ values: [String]) -> String {
        if values.isEmpty { return "[]" }
        return "[" + values.map(quoteString).joined(separator: ", ") + "]"
    }

    private static func isBareKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x41 && v <= 0x5A)
            || (v >= 0x61 && v <= 0x7A)
            || (v >= 0x30 && v <= 0x39)
            || v == 0x5F
            || v == 0x2D
    }
}
