import AppKit
import BrowsererCore

/// Manages the picker's anti-phishing URL bar, fuzzy filter indicator, reusable target rows,
/// and keyboard/click interaction state.
@MainActor
final class PickerViewController: NSViewController {
    static let panelWidth: CGFloat = 324
    private static let maxVisibleRows = 9
    private static let initialRowPoolSize = 10

    var onDecision: ((PickerDecision) -> Void)?
    var onPreferredSizeChange: ((NSSize) -> Void)?

    private let effectView = NSVisualEffectView()
    private let rootStack = NSStackView()

    // Anti-phishing URL bar
    private let headerContainer = NSView()
    private let headerStack = NSStackView()
    private let hostRowStack = NSStackView()
    private let httpBadge = BadgePillView(text: "HTTP", tint: .systemOrange)
    private let userInfoBadge = BadgePillView(text: "USER@", tint: .systemRed)
    private let idnBadge = BadgePillView(text: "IDN", tint: .systemBlue)
    private let hostLabel = NSTextField(labelWithString: "")
    private let pendingBadge = BadgePillView(text: "", tint: .secondaryLabelColor)
    private let pathLabel = NSTextField(labelWithString: "")

    private let dividerView = NSView()

    // Filter bar (shown only while fuzzy filter is active)
    private let filterContainer = NSView()
    private let filterQueryLabel = NSTextField(labelWithString: "")
    private let filterHintLabel = NSTextField(labelWithString: "Esc")

    // Rows list
    private let scrollView = NSScrollView()
    private let rowsStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No matching browsers")
    private var rowPool: [TargetRowView] = []
    private var scrollHeightConstraint: NSLayoutConstraint?

    // Presentation state
    private var currentLink: InterceptedLink?
    private var allTargets: [BrowserTarget] = []
    private var displayedTargets: [BrowserTarget] = []
    private var hotkeysByTarget: [TargetID: Character] = [:]
    private var targetsByHotkey: [Character: BrowserTarget] = [:]
    private var filterQuery = ""
    private var selectedIndex = 0
    private var pendingCount = 0
    private weak var iconProvider: (any BrowserIconProviding)?

    override func loadView() {
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        self.view = effectView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHierarchy()
        preallocateRows()
        updateAppearanceColors()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateAppearanceColors()
    }

    private func buildHierarchy() {
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 0
        effectView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])

        // Header
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 3
        headerContainer.addSubview(headerStack)

        hostRowStack.translatesAutoresizingMaskIntoConstraints = false
        hostRowStack.orientation = .horizontal
        hostRowStack.alignment = .centerY
        hostRowStack.spacing = 5

        hostLabel.translatesAutoresizingMaskIntoConstraints = false
        hostLabel.isEditable = false
        hostLabel.isSelectable = false
        hostLabel.drawsBackground = false
        hostLabel.isBezeled = false
        hostLabel.maximumNumberOfLines = 1
        hostLabel.lineBreakMode = .byTruncatingHead
        hostLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostLabel.setAccessibilityRole(.staticText)

        httpBadge.isHidden = true
        userInfoBadge.isHidden = true
        idnBadge.isHidden = true
        pendingBadge.isHidden = true

        hostRowStack.addArrangedSubview(httpBadge)
        hostRowStack.addArrangedSubview(userInfoBadge)
        hostRowStack.addArrangedSubview(idnBadge)
        hostRowStack.addArrangedSubview(hostLabel)

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostRowStack.addArrangedSubview(spacer)
        hostRowStack.addArrangedSubview(pendingBadge)

        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.isEditable = false
        pathLabel.isSelectable = false
        pathLabel.drawsBackground = false
        pathLabel.isBezeled = false
        pathLabel.font = .systemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.maximumNumberOfLines = 1
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.isHidden = true

        headerStack.addArrangedSubview(hostRowStack)
        headerStack.addArrangedSubview(pathLabel)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 12),
            headerStack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -12),
            headerStack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 9),
            headerStack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8),
            hostRowStack.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
            pathLabel.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
        ])

        rootStack.addArrangedSubview(headerContainer)
        headerContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Divider
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        rootStack.addArrangedSubview(dividerView)
        NSLayoutConstraint.activate([
            dividerView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 1),
        ])

        // Filter bar
        filterContainer.translatesAutoresizingMaskIntoConstraints = false
        filterContainer.isHidden = true

        let searchIcon = NSImageView()
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Filter")
        searchIcon.contentTintColor = .secondaryLabelColor

        filterQueryLabel.translatesAutoresizingMaskIntoConstraints = false
        filterQueryLabel.isEditable = false
        filterQueryLabel.isSelectable = false
        filterQueryLabel.font = .systemFont(ofSize: 12, weight: .medium)
        filterQueryLabel.textColor = .labelColor
        filterQueryLabel.lineBreakMode = .byTruncatingHead

        filterHintLabel.translatesAutoresizingMaskIntoConstraints = false
        filterHintLabel.isEditable = false
        filterHintLabel.isSelectable = false
        filterHintLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        filterHintLabel.textColor = .tertiaryLabelColor

        filterContainer.addSubview(searchIcon)
        filterContainer.addSubview(filterQueryLabel)
        filterContainer.addSubview(filterHintLabel)

        NSLayoutConstraint.activate([
            filterContainer.heightAnchor.constraint(equalToConstant: 26),
            searchIcon.leadingAnchor.constraint(equalTo: filterContainer.leadingAnchor, constant: 12),
            searchIcon.centerYAnchor.constraint(equalTo: filterContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 13),
            searchIcon.heightAnchor.constraint(equalToConstant: 13),

            filterQueryLabel.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            filterQueryLabel.centerYAnchor.constraint(equalTo: filterContainer.centerYAnchor),
            filterQueryLabel.trailingAnchor.constraint(lessThanOrEqualTo: filterHintLabel.leadingAnchor, constant: -6),

            filterHintLabel.trailingAnchor.constraint(equalTo: filterContainer.trailingAnchor, constant: -12),
            filterHintLabel.centerYAnchor.constraint(equalTo: filterContainer.centerYAnchor),
        ])

        rootStack.addArrangedSubview(filterContainer)
        filterContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Scrollable rows list
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = false

        let docView = FlippedDocumentView()
        docView.translatesAutoresizingMaskIntoConstraints = false

        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.edgeInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        docView.addSubview(rowsStack)

        scrollView.documentView = docView
        rootStack.addArrangedSubview(scrollView)

        let heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 44)
        self.scrollHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            scrollView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            heightConstraint,

            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: docView.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
        ])

        // Empty-state label
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 12, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
    }

    private func preallocateRows() {
        for _ in 0..<Self.initialRowPoolSize {
            let row = TargetRowView()
            row.isHidden = true
            rowPool.append(row)
        }
    }

    private func updateAppearanceColors() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            effectView.layer?.borderColor = NSColor.separatorColor.cgColor
            dividerView.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        }
    }

    // MARK: - Configuration

    func configure(
        link: InterceptedLink,
        targets: [BrowserTarget],
        pendingCount: Int,
        psl: PublicSuffixList?,
        hotkeyOverrides: [TargetID: Character],
        iconProvider: (any BrowserIconProviding)?
    ) {
        self.currentLink = link
        self.allTargets = targets
        self.iconProvider = iconProvider
        self.filterQuery = ""
        self.selectedIndex = 0
        self.hotkeysByTarget = HotkeyAssigner.assign(for: targets, overrides: hotkeyOverrides)

        var reverse: [Character: BrowserTarget] = [:]
        reverse.reserveCapacity(hotkeysByTarget.count)
        for target in targets {
            if let key = hotkeysByTarget[target.id] {
                reverse[key] = target
            }
        }
        self.targetsByHotkey = reverse

        updateURLBar(for: link.url, psl: psl)
        updatePendingCount(pendingCount)
        applyFilterAndReload(notifySizeChange: false)
    }

    /// Re-renders the URL bar of the shown link, e.g. once the public suffix list has loaded.
    /// Only the host emphasis depends on it, so the panel size does not change.
    func refreshURLBar(psl: PublicSuffixList?) {
        guard let currentLink else { return }
        updateURLBar(for: currentLink.url, psl: psl)
    }

    func updatePendingCount(_ count: Int) {
        pendingCount = max(0, count)
        if pendingCount > 0 {
            pendingBadge.setText("+\(pendingCount)")
            pendingBadge.isHidden = false
        } else {
            pendingBadge.isHidden = true
        }
    }

    var preferredPanelSize: NSSize {
        let hasPath = !pathLabel.isHidden
        let headerHeight: CGFloat = hasPath ? 46 : 32
        let filterHeight: CGFloat = filterContainer.isHidden ? 0 : 26
        let listHeight = scrollHeightConstraint?.constant ?? 44
        return NSSize(width: Self.panelWidth, height: headerHeight + 1 + filterHeight + listHeight)
    }

    private func updateURLBar(for url: URL, psl: PublicSuffixList?) {
        let info = URLDisplayInfo(url: url, psl: psl)

        httpBadge.isHidden = !info.isInsecureHTTP
        userInfoBadge.isHidden = !info.hasUserInfo
        idnBadge.isHidden = !info.isIDN

        let attributed = NSMutableAttributedString()
        let regularFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

        if let userInfo = info.userInfoDisplay {
            attributed.append(NSAttributedString(
                string: userInfo,
                attributes: [
                    .font: boldFont,
                    .foregroundColor: NSColor.systemRed,
                ]
            ))
        }

        if !info.hostPrefix.isEmpty {
            attributed.append(NSAttributedString(
                string: info.hostPrefix,
                attributes: [
                    .font: regularFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ))
        }

        attributed.append(NSAttributedString(
            string: info.emphasizedHost,
            attributes: [
                .font: boldFont,
                .foregroundColor: NSColor.labelColor,
            ]
        ))

        if let port = info.portDisplay {
            attributed.append(NSAttributedString(
                string: port,
                attributes: [
                    .font: regularFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ))
        }

        hostLabel.attributedStringValue = attributed
        hostLabel.setAccessibilityLabel(buildAccessibleURLDescription(info))

        if info.pathAndQuery.isEmpty {
            pathLabel.stringValue = ""
            pathLabel.isHidden = true
        } else {
            pathLabel.stringValue = info.truncatedPathAndQuery(maxLength: 96)
            pathLabel.isHidden = false
        }
    }

    private func buildAccessibleURLDescription(_ info: URLDisplayInfo) -> String {
        var parts: [String] = []
        if info.isInsecureHTTP { parts.append("Not secure HTTP") }
        if info.hasUserInfo { parts.append("Contains user credentials in URL") }
        if info.isIDN { parts.append("Internationalized domain") }
        parts.append("\(info.hostPrefix)\(info.emphasizedHost)\(info.portDisplay ?? "")")
        return parts.joined(separator: ", ")
    }

    // MARK: - Filtering & Row Rendering

    private func applyFilterAndReload(notifySizeChange: Bool) {
        let isFiltering = !filterQuery.isEmpty
        filterContainer.isHidden = !isFiltering
        filterQueryLabel.stringValue = filterQuery

        if isFiltering {
            displayedTargets = FuzzyMatcher.filter(allTargets, query: filterQuery) { $0.displayName }.map(\.item)
        } else {
            displayedTargets = allTargets
        }

        selectedIndex = 0
        rebuildVisibleRows(showHotkeys: !isFiltering)

        if notifySizeChange {
            onPreferredSizeChange?(preferredPanelSize)
        }
    }

    private func rebuildVisibleRows(showHotkeys: Bool) {
        for view in rowsStack.arrangedSubviews {
            if let row = view as? TargetRowView {
                row.onHover = nil
                row.onActivate = nil
            }
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if displayedTargets.isEmpty {
            emptyLabel.stringValue = allTargets.isEmpty ? "No browsers found" : "No matching browsers"
            emptyLabel.isHidden = false
            rowsStack.addArrangedSubview(emptyLabel)
            emptyLabel.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            scrollHeightConstraint?.constant = 38
            return
        }

        emptyLabel.isHidden = true

        while rowPool.count < displayedTargets.count {
            rowPool.append(TargetRowView())
        }

        for (index, target) in displayedTargets.enumerated() {
            let row = rowPool[index]
            row.isHidden = false
            row.configure(
                target: target,
                icon: iconProvider?.icon(for: target.id),
                hotkey: hotkeysByTarget[target.id],
                showHotkey: showHotkeys,
                isSelected: index == selectedIndex
            )
            row.onHover = { [weak self] in
                self?.updateSelection(to: index)
            }
            row.onActivate = { [weak self] chosen, options in
                self?.onDecision?(.open(chosen, options))
            }
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }

        let visibleCount = min(displayedTargets.count, Self.maxVisibleRows)
        let listHeight = CGFloat(visibleCount) * TargetRowView.rowHeight + 10
        scrollHeightConstraint?.constant = listHeight
        scrollView.contentView.scroll(to: .zero)
    }

    private func updateSelection(to newIndex: Int) {
        guard !displayedTargets.isEmpty else { return }
        let clamped = max(0, min(newIndex, displayedTargets.count - 1))
        guard clamped != selectedIndex else { return }

        if selectedIndex < rowPool.count {
            rowPool[selectedIndex].setSelected(false)
        }
        selectedIndex = clamped
        if selectedIndex < rowPool.count {
            let row = rowPool[selectedIndex]
            row.setSelected(true)
            row.scrollToVisible(row.bounds)
        }
    }

    // MARK: - Keyboard Handling

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Command shortcuts
        if flags.contains(.command) {
            // Reserve Cmd+Enter for Wave 2 ("always open here").
            if event.keyCode == 36 || event.keyCode == 76 {
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyCurrentURL()
                return true
            }
            return false
        }

        if flags.contains(.control) {
            return false
        }

        switch event.keyCode {
        case 53: // Escape
            if !filterQuery.isEmpty {
                filterQuery = ""
                applyFilterAndReload(notifySizeChange: true)
            } else {
                onDecision?(.dismissed)
            }
            return true

        case 126: // Up arrow
            if !displayedTargets.isEmpty {
                let next = (selectedIndex - 1 + displayedTargets.count) % displayedTargets.count
                updateSelection(to: next)
            }
            return true

        case 125: // Down arrow
            if !displayedTargets.isEmpty {
                let next = (selectedIndex + 1) % displayedTargets.count
                updateSelection(to: next)
            }
            return true

        case 36, 76: // Return / Numpad Enter
            if !displayedTargets.isEmpty, selectedIndex < displayedTargets.count {
                let options = LaunchOptions(
                    inBackground: flags.contains(.shift),
                    privateWindow: flags.contains(.option)
                )
                onDecision?(.open(displayedTargets[selectedIndex], options))
            }
            return true

        case 51: // Backspace
            if !filterQuery.isEmpty {
                if flags.contains(.option) {
                    filterQuery = ""
                } else {
                    filterQuery.removeLast()
                }
                applyFilterAndReload(notifySizeChange: true)
            }
            return true

        default:
            break
        }

        // Hotkeys are active only when the fuzzy filter is empty.
        if filterQuery.isEmpty,
           let hotkey = Self.hotkeyCharacter(from: event),
           let target = targetsByHotkey[hotkey]
        {
            let options = LaunchOptions(
                inBackground: flags.contains(.shift),
                privateWindow: flags.contains(.option)
            )
            onDecision?(.open(target, options))
            return true
        }

        // Any other printable key starts or edits the fuzzy filter.
        guard !flags.contains(.option), let typed = Self.printableCharacters(from: event) else {
            return false
        }

        // Avoid starting a filter with a bare spacebar press.
        if filterQuery.isEmpty && typed.trimmingCharacters(in: .whitespaces).isEmpty {
            return true
        }

        filterQuery.append(contentsOf: typed)
        applyFilterAndReload(notifySizeChange: true)
        return true
    }

    private func copyCurrentURL() {
        guard let url = currentLink?.url else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url.absoluteString, forType: .string)
        onDecision?(.copied)
    }

    private static func hotkeyCharacter(from event: NSEvent) -> Character? {
        if let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let first = chars.first,
           let normalized = HotkeyAssigner.normalizedHotkey(first)
        {
            return normalized
        }

        // Handle Shift+digit (e.g. Shift+1 produces '!' on US keyboards).
        switch event.keyCode {
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 23: return "5"
        case 22: return "6"
        case 26: return "7"
        case 28: return "8"
        case 25: return "9"
        default: return nil
        }
    }

    private static func printableCharacters(from event: NSEvent) -> String? {
        guard let chars = event.characters, !chars.isEmpty else { return nil }
        let filtered = chars.unicodeScalars.filter { scalar in
            // Exclude ASCII control chars and Apple private-use function keys (0xF700-0xF8FF).
            scalar.value >= 0x20 && scalar.value != 0x7F && !(scalar.value >= 0xF700 && scalar.value <= 0xF8FF)
        }
        guard !filtered.isEmpty else { return nil }
        return String(String.UnicodeScalarView(filtered))
    }
}

// MARK: - Supporting Views

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class BadgePillView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let tint: NSColor

    init(text: String, tint: NSColor) {
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 4
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = text
        label.font = .systemFont(ofSize: 9.5, weight: .semibold)
        label.alignment = .center
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
        ])

        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setText(_ text: String) {
        label.stringValue = text
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
            label.textColor = tint
        }
    }
}
