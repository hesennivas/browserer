import AppKit
import BrowsererCore
import BrowsererKit
import QuartzCore

/// Manages the picker's anti-phishing URL bar, fuzzy filter indicator, target rows, footer hint
/// and keyboard/click interaction state.
///
/// Rows are kept in the list between presentations and only reconfigured when what they show
/// changes, so presenting the same target list again does no view or layout work beyond the URL bar.
@MainActor
final class PickerViewController: NSViewController {
    static let panelWidth: CGFloat = 324
    private static let maxVisibleRows = 9
    private static let initialRowPoolSize = 10
    private static let filterHeight: CGFloat = 26
    private static let footerHeight: CGFloat = 24
    private static let listInsets: CGFloat = 10
    private static let emptyListHeight: CGFloat = 38
    private static let crossFadeDuration: CFTimeInterval = 0.2

    private static let hostFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    private static let hostBoldFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let pathFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    private static let footerFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    private static let footerKeyFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)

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
    private let pendingBadge = BadgePillView(text: "", tint: .controlAccentColor, emphasized: true)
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

    // Footer hint ("Always open here")
    private let footerContainer = NSView()
    private let footerLabel = NSTextField(labelWithString: "")

    // Presentation state
    private var currentLink: InterceptedLink?
    private var alwaysOpenHost: String?
    private var allTargets: [BrowserTarget] = []
    private var displayedTargets: [BrowserTarget] = []
    private var hotkeyOverrides: [TargetID: Character] = [:]
    private var hotkeysByTarget: [TargetID: Character] = [:]
    private var targetsByHotkey: [Character: BrowserTarget] = [:]
    private var filterQuery = ""
    private var selectedIndex = 0
    private var visibleRowCount = 0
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
        growRowPool(to: Self.initialRowPoolSize)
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

        buildHeader()

        // Divider
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        rootStack.addArrangedSubview(dividerView)
        NSLayoutConstraint.activate([
            dividerView.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 1),
        ])

        buildFilterBar()
        buildList()
        buildFooter()
    }

    private func buildHeader() {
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

        configureLabel(hostLabel, font: Self.hostFont, color: .labelColor, truncation: .byTruncatingHead)
        // Layer-backed so a resolved short link can cross-fade in place.
        hostLabel.wantsLayer = true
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

        configureLabel(pathLabel, font: Self.pathFont, color: .secondaryLabelColor, truncation: .byTruncatingMiddle)
        pathLabel.wantsLayer = true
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
    }

    private func buildFilterBar() {
        filterContainer.translatesAutoresizingMaskIntoConstraints = false
        filterContainer.isHidden = true

        let searchIcon = NSImageView()
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Filter")
        searchIcon.contentTintColor = .secondaryLabelColor

        configureLabel(filterQueryLabel, font: .systemFont(ofSize: 12, weight: .medium), color: .labelColor, truncation: .byTruncatingHead)
        configureLabel(filterHintLabel, font: .monospacedSystemFont(ofSize: 10, weight: .regular), color: .tertiaryLabelColor, truncation: .byClipping)

        filterContainer.addSubview(searchIcon)
        filterContainer.addSubview(filterQueryLabel)
        filterContainer.addSubview(filterHintLabel)

        NSLayoutConstraint.activate([
            filterContainer.heightAnchor.constraint(equalToConstant: Self.filterHeight),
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
    }

    private func buildList() {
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
        rowsStack.detachesHiddenViews = true
        rowsStack.edgeInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        docView.addSubview(rowsStack)

        scrollView.documentView = docView
        rootStack.addArrangedSubview(scrollView)

        let heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: Self.emptyListHeight)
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

        // Empty-state label: permanently in the list, shown instead of the rows.
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 12, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        rowsStack.addArrangedSubview(emptyLabel)
        emptyLabel.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
    }

    private func buildFooter() {
        footerContainer.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.isHidden = true

        configureLabel(footerLabel, font: Self.footerFont, color: .tertiaryLabelColor, truncation: .byTruncatingMiddle)
        footerLabel.wantsLayer = true
        footerContainer.addSubview(footerLabel)

        NSLayoutConstraint.activate([
            footerContainer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
            footerLabel.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 14),
            footerLabel.trailingAnchor.constraint(lessThanOrEqualTo: footerContainer.trailingAnchor, constant: -14),
            footerLabel.topAnchor.constraint(equalTo: footerContainer.topAnchor, constant: 1),
        ])

        rootStack.addArrangedSubview(footerContainer)
        footerContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func configureLabel(_ label: NSTextField, font: NSFont, color: NSColor, truncation: NSLineBreakMode) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = 1
        label.lineBreakMode = truncation
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func growRowPool(to count: Int) {
        while rowPool.count < count {
            let row = TargetRowView(index: rowPool.count)
            row.isHidden = true
            row.onHover = { [weak self] index in
                self?.updateSelection(to: index)
            }
            row.onActivate = { [weak self] index, options, always in
                self?.activateRow(at: index, options: options, always: always)
            }
            rowPool.append(row)
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
    }

    private func updateAppearanceColors() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            effectView.layer?.borderColor = NSColor.separatorColor.cgColor
            dividerView.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        }
    }

    // MARK: - Configuration

    /// Sets the target list and hotkey overrides and configures the rows for them, without a link.
    /// Called ahead of time (when the target list or settings change) so `configure` finds the
    /// rows ready. Cheap when nothing changed.
    func prepare(targets: [BrowserTarget], hotkeyOverrides: [TargetID: Character], iconProvider: (any BrowserIconProviding)?) {
        loadViewIfNeeded()
        self.iconProvider = iconProvider
        if targets != allTargets || hotkeyOverrides != self.hotkeyOverrides {
            allTargets = targets
            self.hotkeyOverrides = hotkeyOverrides
            updateHotkeys()
        }
        if filterQuery.isEmpty {
            displayedTargets = allTargets
        }
        renderRows()
    }

    /// Shows `link`. With `preservingState` (the same link shown again with a fresh target list),
    /// the filter and the selected target are kept.
    func configure(
        link: InterceptedLink,
        targets: [BrowserTarget],
        pendingCount: Int,
        psl: PublicSuffixList?,
        hotkeyOverrides: [TargetID: Character],
        iconProvider: (any BrowserIconProviding)?,
        preservingState: Bool = false
    ) {
        let selectedID = preservingState && selectedIndex < displayedTargets.count ? displayedTargets[selectedIndex].id : nil
        if !preservingState {
            filterQuery = ""
        }
        if !filterQuery.isEmpty {
            displayedTargets = FuzzyMatcher.filter(targets, query: filterQuery) { $0.displayName }.map(\.item)
        }
        selectedIndex = 0
        prepare(targets: targets, hotkeyOverrides: hotkeyOverrides, iconProvider: iconProvider)

        currentLink = link
        updateURLBar(for: link.url, psl: psl, animated: false, keepPathRow: false)
        updatePendingCount(pendingCount, animated: false)
        updateFilterBar()

        if let selectedID, let index = displayedTargets.firstIndex(where: { $0.id == selectedID }) {
            updateSelection(to: index)
        } else {
            scrollView.contentView.scroll(to: .zero)
        }
        updateFooter(animated: false)
    }

    /// Re-renders the URL bar of the shown link, e.g. once the public suffix list has loaded.
    /// Only the host emphasis depends on it, so the panel size does not change.
    func refreshURLBar(psl: PublicSuffixList?) {
        guard let currentLink else { return }
        updateURLBar(for: currentLink.url, psl: psl, animated: false, keepPathRow: true)
    }

    /// Shows `url` for the current link in place (a short link resolved): the text cross-fades and
    /// the header keeps its height, so nothing moves under the pointer.
    func updateURL(_ url: URL, psl: PublicSuffixList?) {
        guard var link = currentLink, link.url != url else { return }
        link.url = url
        currentLink = link
        let hadPath = !pathLabel.isHidden
        updateURLBar(for: url, psl: psl, animated: true, keepPathRow: true)
        updateFooter(animated: true)
        if hadPath != !pathLabel.isHidden {
            onPreferredSizeChange?(preferredPanelSize)
        }
    }

    func updatePendingCount(_ count: Int, animated: Bool = true) {
        let newCount = max(0, count)
        let oldCount = pendingCount
        pendingCount = newCount
        guard newCount > 0 else {
            pendingBadge.isHidden = true
            return
        }
        let label = PickerText.pendingAccessibilityLabel(newCount)
        pendingBadge.setText("+\(newCount)")
        pendingBadge.setAccessibilityLabel(label)
        pendingBadge.toolTip = label
        let wasHidden = pendingBadge.isHidden
        pendingBadge.isHidden = false
        guard animated, newCount != oldCount else { return }
        if newCount > oldCount {
            pendingBadge.pulse(appearing: wasHidden)
        }
        NSAccessibility.post(element: pendingBadge, notification: .valueChanged)
    }

    /// The panel size for the current content, exactly what Auto Layout will produce, so ordering
    /// the panel in does not trigger a second resize. Measured once per layout state and cached.
    var preferredPanelSize: NSSize {
        let key = LayoutKey(
            hasPath: !pathLabel.isHidden,
            hasFilter: !filterContainer.isHidden,
            hasFooter: !footerContainer.isHidden,
            hasPending: !pendingBadge.isHidden,
            listHeight: scrollHeightConstraint?.constant ?? Self.emptyListHeight
        )
        if let height = measuredHeights[key] {
            return NSSize(width: Self.panelWidth, height: height)
        }
        let height = ceil(rootStack.fittingSize.height)
        measuredHeights[key] = height
        return NSSize(width: Self.panelWidth, height: height)
    }

    private struct LayoutKey: Hashable {
        var hasPath: Bool
        var hasFilter: Bool
        var hasFooter: Bool
        var hasPending: Bool
        var listHeight: CGFloat
    }

    private var measuredHeights: [LayoutKey: CGFloat] = [:]

    /// Measures the panel heights a link can need with `rowCount` targets (with and without a path
    /// row, with the footer), so `present` never pays for a layout pass to size the panel.
    func premeasure(rowCount: Int) {
        loadViewIfNeeded()
        let pathWasHidden = pathLabel.isHidden
        let footerWasHidden = footerContainer.isHidden
        let listHeight = scrollHeightConstraint?.constant
        scrollHeightConstraint?.constant = Self.listHeight(rowCount: rowCount)
        for hasPath in [false, true] {
            pathLabel.isHidden = !hasPath
            footerContainer.isHidden = rowCount == 0
            _ = preferredPanelSize
        }
        pathLabel.isHidden = pathWasHidden
        footerContainer.isHidden = footerWasHidden
        if let listHeight { scrollHeightConstraint?.constant = listHeight }
    }

    private static func listHeight(rowCount: Int) -> CGFloat {
        rowCount == 0 ? emptyListHeight : CGFloat(min(rowCount, maxVisibleRows)) * TargetRowView.rowHeight + listInsets
    }

    /// While true the rows are configured and laid out but not drawn (see `PickerController.prewarm`).
    var defersRowDrawing: Bool {
        get { rowsStack.isHidden }
        set {
            loadViewIfNeeded()
            if rowsStack.isHidden != newValue { rowsStack.isHidden = newValue }
        }
    }

    private func updateHotkeys() {
        hotkeysByTarget = HotkeyAssigner.assign(for: allTargets, overrides: hotkeyOverrides)
        var reverse: [Character: BrowserTarget] = [:]
        reverse.reserveCapacity(hotkeysByTarget.count)
        for target in allTargets {
            if let key = hotkeysByTarget[target.id] {
                reverse[key] = target
            }
        }
        targetsByHotkey = reverse
    }

    private func updateURLBar(for url: URL, psl: PublicSuffixList?, animated: Bool, keepPathRow: Bool) {
        let info = URLDisplayInfo(url: url, psl: psl)
        alwaysOpenHost = PickerText.alwaysOpenHost(for: url)

        if animated {
            crossFade(hostLabel)
            crossFade(pathLabel)
        }

        httpBadge.isHidden = !info.isInsecureHTTP
        userInfoBadge.isHidden = !info.hasUserInfo
        idnBadge.isHidden = !info.isIDN

        let attributed = NSMutableAttributedString()
        if let userInfo = info.userInfoDisplay {
            attributed.append(NSAttributedString(
                string: userInfo,
                attributes: [.font: Self.hostBoldFont, .foregroundColor: NSColor.systemRed]
            ))
        }
        if !info.hostPrefix.isEmpty {
            attributed.append(NSAttributedString(
                string: info.hostPrefix,
                attributes: [.font: Self.hostFont, .foregroundColor: NSColor.secondaryLabelColor]
            ))
        }
        attributed.append(NSAttributedString(
            string: info.emphasizedHost,
            attributes: [.font: Self.hostBoldFont, .foregroundColor: NSColor.labelColor]
        ))
        if let port = info.portDisplay {
            attributed.append(NSAttributedString(
                string: port,
                attributes: [.font: Self.hostFont, .foregroundColor: NSColor.secondaryLabelColor]
            ))
        }

        hostLabel.attributedStringValue = attributed
        hostLabel.setAccessibilityLabel(buildAccessibleURLDescription(info))

        if info.pathAndQuery.isEmpty {
            pathLabel.stringValue = ""
            // While the same link is shown, keep the row so the header does not change height.
            if !keepPathRow { pathLabel.isHidden = true }
        } else {
            pathLabel.stringValue = info.truncatedPathAndQuery(maxLength: 96)
            pathLabel.isHidden = false
        }
    }

    private func crossFade(_ view: NSView) {
        guard let layer = view.layer else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = Self.crossFadeDuration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(transition, forKey: "contents")
    }

    private func buildAccessibleURLDescription(_ info: URLDisplayInfo) -> String {
        var parts: [String] = []
        if info.isInsecureHTTP { parts.append("Not secure HTTP") }
        if info.hasUserInfo { parts.append("Contains user credentials in URL") }
        if info.isIDN { parts.append("Internationalized domain") }
        parts.append("\(info.hostPrefix)\(info.emphasizedHost)\(info.portDisplay ?? "")")
        return parts.joined(separator: ", ")
    }

    private func updateFooter(animated: Bool) {
        guard let host = alwaysOpenHost, !displayedTargets.isEmpty else {
            footerContainer.isHidden = true
            for row in rowPool.prefix(visibleRowCount) { row.alwaysOpenActionName = nil }
            return
        }
        let hint = PickerText.alwaysOpenHint(host: host)
        if animated { crossFade(footerLabel) }
        // Only glyphs the system font has: one it lacks (such as U+21A9 for Return) makes the first
        // present search the font fallback list, which took about 20 ms.
        let text = NSMutableAttributedString(
            string: "\u{2318}\u{23CE}  ",
            attributes: [.font: Self.footerKeyFont, .foregroundColor: NSColor.secondaryLabelColor]
        )
        text.append(NSAttributedString(string: hint, attributes: [.font: Self.footerFont, .foregroundColor: NSColor.tertiaryLabelColor]))
        footerLabel.attributedStringValue = text
        footerLabel.setAccessibilityLabel("Command Return: \(hint)")
        if footerContainer.isHidden { footerContainer.isHidden = false }
        for row in rowPool.prefix(visibleRowCount) { row.alwaysOpenActionName = hint }
    }

    // MARK: - Filtering & Row Rendering

    private func applyFilterAndReload() {
        if filterQuery.isEmpty {
            displayedTargets = allTargets
        } else {
            displayedTargets = FuzzyMatcher.filter(allTargets, query: filterQuery) { $0.displayName }.map(\.item)
        }
        selectedIndex = 0
        updateFilterBar()
        renderRows()
        updateFooter(animated: false)
        scrollView.contentView.scroll(to: .zero)
        onPreferredSizeChange?(preferredPanelSize)
    }

    private func updateFilterBar() {
        let isFiltering = !filterQuery.isEmpty
        if filterContainer.isHidden == isFiltering {
            filterContainer.isHidden = !isFiltering
        }
        filterQueryLabel.stringValue = filterQuery
    }

    /// Configures the first `displayedTargets.count` rows and hides the rest. Rows whose content
    /// did not change are left alone.
    private func renderRows() {
        let showHotkeys = filterQuery.isEmpty
        let count = displayedTargets.count

        if count == 0 {
            emptyLabel.stringValue = allTargets.isEmpty ? "No browsers found" : "No matching browsers"
            if emptyLabel.isHidden { emptyLabel.isHidden = false }
        } else if !emptyLabel.isHidden {
            emptyLabel.isHidden = true
        }

        growRowPool(to: count)
        for (index, target) in displayedTargets.enumerated() {
            let row = rowPool[index]
            let content = TargetRowView.Content(
                target: target,
                icon: iconProvider?.icon(for: target.id),
                avatar: target.profile == nil ? nil : iconProvider?.avatar(for: target.id),
                hotkey: showHotkeys ? hotkeysByTarget[target.id] : nil
            )
            row.configure(content, isSelected: index == selectedIndex)
            if row.isHidden { row.isHidden = false }
        }
        if visibleRowCount > count {
            for row in rowPool[count..<visibleRowCount] {
                row.isHidden = true
                row.alwaysOpenActionName = nil
            }
        }
        visibleRowCount = count

        let listHeight = Self.listHeight(rowCount: count)
        if scrollHeightConstraint?.constant != listHeight {
            scrollHeightConstraint?.constant = listHeight
        }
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
            NSAccessibility.post(element: row, notification: .focusedUIElementChanged)
        }
    }

    private func activateRow(at index: Int, options: LaunchOptions, always: Bool) {
        guard index < displayedTargets.count else { return }
        decide(displayedTargets[index], options: options, always: always)
    }

    /// Reports the choice; "always" falls back to a plain open when the link has no host to
    /// remember.
    private func decide(_ target: BrowserTarget, options: LaunchOptions, always: Bool) {
        if always, alwaysOpenHost != nil {
            onDecision?(.openAlways(target, options))
        } else {
            onDecision?(.open(target, options))
        }
    }

    // MARK: - Keyboard Handling

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let options = LaunchOptions(inBackground: flags.contains(.shift), privateWindow: flags.contains(.option))

        // Command shortcuts
        if flags.contains(.command) {
            // Cmd+Return: open in the selected target and always open this host there.
            if event.keyCode == 36 || event.keyCode == 76 {
                if selectedIndex < displayedTargets.count {
                    decide(displayedTargets[selectedIndex], options: options, always: true)
                }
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
                applyFilterAndReload()
            } else {
                onDecision?(.dismissed)
            }
            return true

        case 126: // Up arrow
            if !displayedTargets.isEmpty {
                updateSelection(to: (selectedIndex - 1 + displayedTargets.count) % displayedTargets.count)
            }
            return true

        case 125: // Down arrow
            if !displayedTargets.isEmpty {
                updateSelection(to: (selectedIndex + 1) % displayedTargets.count)
            }
            return true

        case 36, 76: // Return / Numpad Enter
            if selectedIndex < displayedTargets.count {
                decide(displayedTargets[selectedIndex], options: options, always: false)
            }
            return true

        case 51: // Backspace
            if !filterQuery.isEmpty {
                if flags.contains(.option) {
                    filterQuery = ""
                } else {
                    filterQuery.removeLast()
                }
                applyFilterAndReload()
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
            decide(target, options: options, always: false)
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
        applyFilterAndReload()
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
    /// Emphasized pills (the pending count) are filled with the tint, with white text.
    private let emphasized: Bool

    init(text: String, tint: NSColor, emphasized: Bool = false) {
        self.tint = tint
        self.emphasized = emphasized
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = emphasized ? 7.5 : 4
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = text
        label.font = emphasized
            ? .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            : .systemFont(ofSize: 9.5, weight: .semibold)
        label.alignment = .center
        label.setAccessibilityElement(false)
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: emphasized ? 6 : 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: emphasized ? -6 : -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setText(_ text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
    }

    /// A short bump in size (and a fade-in when it appears) that draws the eye to a changed
    /// count without moving anything else.
    func pulse(appearing: Bool) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bounds = layer.bounds
        // View-backing layers are anchored at their origin: scale around the center explicitly.
        let grow = CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(-bounds.midX, -bounds.midY, 0),
                CATransform3DMakeScale(1.18, 1.18, 1)
            ),
            CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        )
        let scale = CAKeyframeAnimation(keyPath: "transform")
        scale.values = [CATransform3DIdentity, grow, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
        scale.keyTimes = [0, 0.4, 1]
        scale.duration = 0.28
        scale.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        layer.add(scale, forKey: "pulse")

        if appearing {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.18
            layer.add(fade, forKey: "appear")
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if emphasized {
                layer?.backgroundColor = tint.withAlphaComponent(0.9).cgColor
                label.textColor = .white
            } else {
                layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
                label.textColor = tint
            }
        }
    }
}
