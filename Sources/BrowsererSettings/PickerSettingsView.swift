import AppKit
import BrowsererCore
import SwiftUI

/// The Picker tab: which style the picker has, and which browsers are in it. The style cards are
/// drawn from the current settings, so every change shows where each browser ends up.
struct PickerSettingsView: View {
    @Environment(SettingsModel.self) private var model
    let services: SettingsServices

    /// More zones than this still work, but each gets harder to hit without looking.
    private static let comfortableZoneCount = 8

    private var style: LinkPickerStyle { model.config.general.pickerStyle }

    var body: some View {
        Form {
            if model.loadError != nil || model.writeError != nil {
                Section {
                    ConfigStatusBanner()
                }
            }

            Section {
                HStack(spacing: 12) {
                    StyleCard(style: .donut, title: "Donut", detail: "Move toward a browser. No second click.") {
                        DonutPreview(targets: model.targets(for: .donut), icons: services.icons)
                    }
                    StyleCard(style: .list, title: "List", detail: "Click a browser or press its key.") {
                        ListPreview(targets: model.targets(for: .list), icons: services.icons)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Picker style")
            } header: {
                Text("Style")
            }

            browsers

            Section {
                if style == .list {
                    Picker("Position", selection: model.binding(\.general.pickerPosition)) {
                        Text("At the pointer").tag(PickerPosition.cursor)
                        Text("Center of the screen").tag(PickerPosition.center)
                    }
                }
                Picker(selection: model.binding(\.general.forcePickerModifier)) {
                    Text("None").tag(ModifierKey?.none)
                    Divider()
                    ForEach(ModifierKey.allCases, id: \.self) { key in
                        Text(Self.name(of: key)).tag(ModifierKey?.some(key))
                    }
                } label: {
                    Text("Always show the picker while holding")
                    Text("Hold this key when clicking a link to skip your rules and choose a browser.")
                }
            } header: {
                Text("Behavior")
            } footer: {
                if style == .donut {
                    Text("Once the donut is open, press Option for a private window, Shift to open in the background, or Command to always open the site there, then move. Click the middle or press Esc to skip the link.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var browsers: some View {
        Section {
            if style == .list {
                Picker("The list shows", selection: Binding(
                    get: { model.config.targets.onlySelected },
                    set: { model.setListShowsOnlySelected($0) }
                )) {
                    Text("Every browser").tag(false)
                    Text("Only the browsers I select").tag(true)
                }
            }
            if model.picksFromSelection {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(model.pickableTargets) { target in
                        BrowserChip(target: target, icons: services.icons)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Browsers in the picker")
            }
            HStack {
                Text(orderHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Order and Hotkeys...") { services.showTab(.browsers) }
            }
        } header: {
            Text("Browsers")
        }
    }

    private var orderHint: String {
        if style == .donut, model.shownTargets.count > Self.comfortableZoneCount {
            return "With more than \(Self.comfortableZoneCount) browsers the zones get hard to tell apart. Fewer is faster."
        }
        switch (style, model.picksFromSelection) {
        case (.donut, _): return "Click to add or remove. The first browser is at the top, the rest follow clockwise."
        case (.list, true): return "Click to add or remove."
        case (.list, false): return "Newly installed browsers are added by themselves. Hide single ones in the Browsers tab."
        }
    }

    private static func name(of key: ModifierKey) -> String {
        switch key {
        case .shift: "Shift"
        case .control: "Control"
        case .option: "Option"
        case .command: "Command"
        case .function: "Fn"
        }
    }
}

// MARK: - Style cards

/// One picker style as a radio button with a live preview.
private struct StyleCard<Preview: View>: View {
    @Environment(SettingsModel.self) private var model
    let style: LinkPickerStyle
    let title: String
    let detail: String
    @ViewBuilder let preview: Preview

    var body: some View {
        let isOn = model.config.general.pickerStyle == style
        Button {
            model.setPickerStyle(style)
        } label: {
            VStack(spacing: 10) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: 172)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).fontWeight(.medium)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(8)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isOn ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isOn ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(detail)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The donut at a smaller scale, with the browsers in their real positions. Pointing at a zone
/// highlights it, as in the picker.
private struct DonutPreview: View {
    let targets: [BrowserTarget]
    let icons: TargetIcons
    @State private var hovered: Int?

    private static let diameter: Double = 156

    var body: some View {
        let layout = DonutLayout(zoneCount: targets.count)
        let scale = Self.diameter / (2 * layout.outerRadius)
        ZStack {
            Ring(layout: layout)
                .fill(Color(nsColor: .controlBackgroundColor), style: FillStyle(eoFill: true))
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            if let hovered, hovered < targets.count {
                Zone(layout: layout, index: hovered)
                    .fill(Color.accentColor.opacity(0.85), style: FillStyle(eoFill: true))
            }
            Ring(layout: layout, showsDividers: true)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
                let offset = DonutLayout.offset(angle: layout.middleAngle(of: index), radius: layout.middleRadius * scale)
                TargetIconView(target: target, icons: icons, size: min(28, 42 * scale))
                    .offset(x: offset.dx, y: -offset.dy)
            }
            Image(systemName: "cursorarrow")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case let .active(point) = phase else {
                hovered = nil
                return
            }
            let region = layout.region(
                dx: (point.x - Self.diameter / 2) / scale, dy: (Self.diameter / 2 - point.y) / scale
            )
            switch region {
            case let .hole(aimedAt): hovered = aimedAt
            case let .zone(index): hovered = index
            case .beyond, nil: hovered = nil
            }
        }
        .animation(.easeOut(duration: 0.2), value: targets)
    }

    private struct Ring: Shape {
        let layout: DonutLayout
        var showsDividers = false

        func path(in rect: CGRect) -> Path {
            let scale = rect.width / 2 / layout.outerRadius
            var path = Path()
            for radius in [layout.outerRadius * scale, layout.innerRadius * scale] {
                path.addEllipse(in: CGRect(x: rect.midX - radius, y: rect.midY - radius, width: 2 * radius, height: 2 * radius))
            }
            guard showsDividers, layout.zoneCount > 1 else { return path }
            for index in 0..<layout.zoneCount {
                let angle = layout.middleAngle(of: index) + layout.sweep / 2
                for (radius, isStart) in [(layout.innerRadius, true), (layout.outerRadius, false)] {
                    let offset = DonutLayout.offset(angle: angle, radius: radius * scale)
                    let point = CGPoint(x: rect.midX + offset.dx, y: rect.midY - offset.dy)
                    if isStart { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            return path
        }
    }

    private struct Zone: Shape {
        let layout: DonutLayout
        let index: Int

        func path(in rect: CGRect) -> Path {
            let scale = rect.width / 2 / layout.outerRadius
            let center = CGPoint(x: rect.midX, y: rect.midY)
            // Shapes measure angles clockwise from the right.
            let start = Angle(radians: layout.middleAngle(of: index) - layout.sweep / 2 - .pi / 2)
            let end = start + Angle(radians: layout.sweep)
            var path = Path()
            path.addArc(center: center, radius: layout.outerRadius * scale, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: layout.innerRadius * scale, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
            return path
        }
    }
}

/// The list at a smaller scale, with the first browsers in it.
private struct ListPreview: View {
    let targets: [BrowserTarget]
    let icons: TargetIcons

    private static let maxRows = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("example.com")
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(targets.prefix(Self.maxRows).enumerated()), id: \.element.id) { index, target in
                    HStack(spacing: 6) {
                        TargetIconView(target: target, icons: icons, size: 14)
                        TargetNameView(target: target)
                            .font(.system(size: 9))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(index == 0 ? Color.white : Color.primary)
                    .padding(.horizontal, 5)
                    .frame(height: 20)
                    .background(index == 0 ? Color.accentColor.opacity(0.85) : .clear, in: RoundedRectangle(cornerRadius: 4))
                }
                if targets.count > Self.maxRows {
                    Text("\(targets.count - Self.maxRows) more")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                }
            }
            .padding(3)
        }
        .frame(width: 156)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }
}

/// A browser that is in the picker or not: click to change it.
private struct BrowserChip: View {
    @Environment(SettingsModel.self) private var model
    let target: BrowserTarget
    let icons: TargetIcons

    var body: some View {
        let isOn = model.isShown(target.id)
        let canChange = model.canChangeShown(target.id)
        Button {
            model.setShown(!isOn, for: target.id)
        } label: {
            VStack(spacing: 5) {
                TargetIconView(target: target, icons: icons, size: 28)
                    .saturation(isOn ? 1 : 0)
                    .opacity(isOn ? 1 : 0.5)
                Text(PickerText.shortName(for: target))
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(isOn ? .primary : .secondary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)), in: shape)
            .overlay(shape.strokeBorder(isOn ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, Color.accentColor)
                        .font(.system(size: 12))
                        .padding(5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!canChange)
        .help(canChange ? target.displayName : "The picker needs at least one browser")
        .accessibilityLabel(target.displayName)
        .accessibilityValue(isOn ? "In the picker" : "Not in the picker")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8) }
}
