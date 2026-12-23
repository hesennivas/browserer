import AppKit
import BrowsererCore
import BrowsererKit
import SwiftUI

struct RulesSettingsView: View {
    @Environment(SettingsModel.self) private var model
    let services: SettingsServices

    @State private var selection: Int?
    @State private var editing: RuleEditing?

    private struct Row: Identifiable {
        let id: Int
        let rule: RoutingRule
    }

    /// The rule being edited: a new one, or the one at `index`.
    struct RuleEditing: Identifiable {
        let index: Int?
        let draft: RuleDraft
        var id: String { index.map(String.init) ?? "new" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Only while there is something to report: an empty banner still adds stack spacing.
            if model.loadError != nil || model.writeError != nil {
                ConfigStatusBanner()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Rules").font(.headline)
                Text("Links that match a rule open without the picker. Rules are tried from top to bottom; hold the force-picker key to skip them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            table
            toolbar

            GroupBox {
                RoutingSimulatorView(catalog: services.apps)
                    .padding(6)
            } label: {
                Text("Test a Link")
            }
        }
        .padding(20)
        #if DEBUG
        .onAppear {
            // Development aid: `-BrowsererEditRule <index>` opens the editor for a rule.
            if let index = UserDefaults.standard.object(forKey: "BrowsererEditRule") as? Int ?? (UserDefaults.standard.string(forKey: "BrowsererEditRule")).flatMap(Int.init) {
                edit(index)
            }
        }
        #endif
        .sheet(item: $editing) { editing in
            RuleEditorView(
                title: editing.index == nil ? "New Rule" : "Edit Rule",
                draft: editing.draft,
                targets: model.targets,
                icons: services.icons,
                catalog: services.apps
            ) { rule in
                if let index = editing.index {
                    model.replaceRule(at: index, with: rule)
                    selection = index
                } else {
                    model.addRule(rule)
                    selection = model.config.rules.count - 1
                }
            }
        }
    }

    private var rows: [Row] {
        model.config.rules.enumerated().map { Row(id: $0.offset, rule: $0.element) }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("Name") { row in
                Text(row.rule.name)
            }
            .width(min: 90, ideal: 140)
            TableColumn("When") { row in
                Text(row.rule.conditionSummary).foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 220)
            TableColumn("Opens In") { row in
                if let target = model.target(for: row.rule.target) {
                    HStack(spacing: 6) {
                        TargetIconView(target: target, icons: services.icons, size: 16)
                        TargetNameView(target: target)
                    }
                } else {
                    Text("\(row.rule.target.rawValue) (not installed)").foregroundStyle(.secondary)
                }
            }
            .width(min: 120, ideal: 180)
        }
        .contextMenu(forSelectionType: Int.self) { indices in
            if let index = indices.first {
                Button("Edit...") { edit(index) }
                Button("Duplicate") { duplicate(index) }
                Divider()
                Button("Move Up") { move(index, by: -1) }.disabled(index == 0)
                Button("Move Down") { move(index, by: 1) }.disabled(index == model.config.rules.count - 1)
                Divider()
                Button("Delete", role: .destructive) { delete(index) }
            }
        } primaryAction: { indices in
            if let index = indices.first { edit(index) }
        }
        .onDeleteCommand {
            if let selection { delete(selection) }
        }
        .overlay {
            if model.config.rules.isEmpty {
                Text("No rules yet. Every link shows the picker.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 170)
        .accessibilityLabel("Rules")
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button {
                    editing = RuleEditing(index: nil, draft: newDraft())
                } label: {
                    Image(systemName: "plus").frame(width: 22, height: 18)
                }
                .help("Add a rule")
                .accessibilityLabel("Add rule")
                Button {
                    if let selection { delete(selection) }
                } label: {
                    Image(systemName: "minus").frame(width: 22, height: 18)
                }
                .disabled(selection == nil)
                .help("Delete the selected rule")
                .accessibilityLabel("Delete rule")
            }
            .buttonStyle(.borderless)

            Button("Edit...") { if let selection { edit(selection) } }
                .disabled(selection == nil)
            Button("Duplicate") { if let selection { duplicate(selection) } }
                .disabled(selection == nil)

            Spacer()

            Button {
                if let selection { move(selection, by: -1) }
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled((selection ?? 0) == 0)
            .help("Move the selected rule up")
            .accessibilityLabel("Move rule up")
            Button {
                if let selection { move(selection, by: 1) }
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(selection == nil || selection == model.config.rules.count - 1)
            .help("Move the selected rule down")
            .accessibilityLabel("Move rule down")
        }
        .controlSize(.small)
    }

    private func newDraft() -> RuleDraft {
        RuleDraft(name: "Rule \(model.config.rules.count + 1)", target: model.shownTargets.first?.id)
    }

    private func edit(_ index: Int) {
        guard model.config.rules.indices.contains(index) else { return }
        editing = RuleEditing(index: index, draft: RuleDraft(model.config.rules[index]))
    }

    private func duplicate(_ index: Int) {
        if let copy = model.duplicateRule(at: index) { selection = copy }
    }

    private func move(_ index: Int, by delta: Int) {
        if let moved = model.moveRule(at: index, by: delta) { selection = moved }
    }

    private func delete(_ index: Int) {
        model.deleteRules(at: IndexSet(integer: index))
        let count = model.config.rules.count
        selection = count == 0 ? nil : min(index, count - 1)
    }
}

// MARK: - Editor

private struct RuleEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State var draft: RuleDraft
    let targets: [BrowserTarget]
    let icons: TargetIcons
    let catalog: AppCatalog
    let onSave: (RoutingRule) -> Void

    init(
        title: String,
        draft: RuleDraft,
        targets: [BrowserTarget],
        icons: TargetIcons,
        catalog: AppCatalog,
        onSave: @escaping (RoutingRule) -> Void
    ) {
        self.title = title
        self._draft = State(initialValue: draft)
        self.targets = targets
        self.icons = icons
        self.catalog = catalog
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Work links"))
                } header: {
                    Text(title).font(.headline)
                }

                Section {
                    LabeledContent("Source app") {
                        HStack(spacing: 6) {
                            TextField("Source app", text: $draft.sourceApp, prompt: Text("Any app, or a bundle id"))
                                .labelsHidden()
                            AppPickerMenu(bundleID: $draft.sourceApp, catalog: catalog)
                        }
                    }
                    if let name = catalog.name(for: draft.sourceApp.trimmingCharacters(in: .whitespaces)) {
                        Text("Links clicked in \(name)").font(.caption).foregroundStyle(.secondary)
                    }

                    TextField("Host", text: $draft.host, prompt: Text("example.com or *.example.com"))
                    if let problem = draft.hostProblem {
                        Label(problem.description, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if draft.host.hasPrefix("*.") {
                        Text("Also matches \(draft.host.dropFirst(2)) itself.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    TextField("Path prefix", text: $draft.pathPrefix, prompt: Text("/docs"))
                    if draft.issues.contains(.pathPrefix) {
                        Label(RuleDraft.Issue.pathPrefix.description, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("When a link matches all of")
                } footer: {
                    Text("Leave a field empty to match anything.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Open in", selection: $draft.target) {
                        Text("Choose...").tag(TargetID?.none)
                        if let current = draft.target, !targets.contains(where: { $0.id == current }) {
                            Text("\(current.rawValue) (not installed)").tag(TargetID?.some(current))
                        }
                        ForEach(targets) { target in
                            Text(target.displayName).tag(TargetID?.some(target.id))
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if let issue = draft.issues.first(where: { $0 != .pathPrefix && !Self.isHostIssue($0) }) {
                    Text(issue.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let rule = draft.rule else { return }
                    onSave(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.rule == nil)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
    }

    private static func isHostIssue(_ issue: RuleDraft.Issue) -> Bool {
        if case .host = issue { return true }
        return false
    }
}

// MARK: - Simulator

private struct RoutingSimulatorView: View {
    @Environment(SettingsModel.self) private var model
    let catalog: AppCatalog

    #if DEBUG
    // Development aid: `-BrowsererTestURL <url>` fills in the link to test.
    @State private var urlText = UserDefaults.standard.string(forKey: "BrowsererTestURL") ?? ""
    #else
    @State private var urlText = ""
    #endif
    @State private var sourceApp = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Link", text: $urlText, prompt: Text(verbatim: "Paste a link, e.g. https://github.com/org/repo"))
                    .labelsHidden()
                    .accessibilityLabel("Link to test")
            }
            HStack(spacing: 6) {
                Text("Clicked in")
                    .foregroundStyle(.secondary)
                TextField("Source app", text: $sourceApp, prompt: Text("Any app"))
                    .labelsHidden()
                    .accessibilityLabel("Source app to test")
                AppPickerMenu(bundleID: $sourceApp, catalog: catalog)
            }
            result
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var result: some View {
        if urlText.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("See which rule a link would match and where it would open.")
                .foregroundStyle(.secondary)
        } else {
            switch model.simulate(urlText, sourceBundleID: sourceApp.trimmingCharacters(in: .whitespaces)) {
            case .invalidURL:
                Label("Not an http or https link", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            case .picker:
                Label("No rule matches: the picker is shown.", systemImage: "list.bullet.rectangle")
            case let .rule(rule, target, url):
                VStack(alignment: .leading, spacing: 2) {
                    Label {
                        Text("Rule \u{201C}\(rule.name)\u{201D} matches: opens in ") + Text(target.displayName).fontWeight(.semibold)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    urlNote(url)
                }
            case let .handoff(target, url):
                VStack(alignment: .leading, spacing: 2) {
                    Label {
                        Text("Opens in ") + Text(target.displayName).fontWeight(.semibold) + Text(" (app hand-off)")
                    } icon: {
                        Image(systemName: "arrow.up.forward.app.fill").foregroundStyle(.blue)
                    }
                    urlNote(url)
                }
            }
        }
    }

    @ViewBuilder
    private func urlNote(_ url: URL) -> some View {
        if url.absoluteString != urlText.trimmingCharacters(in: .whitespacesAndNewlines) {
            Text(url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}
