import AIEnvCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RulesetsView: View {
    @Bindable var store: AppStore

    @State private var remoteURLString: String = ""
    @State private var pendingUpdateData: Data?
    @State private var pendingUpdateSource: String?
    @State private var pendingDiffSummary: RulesetDiffSummary?
    @State private var showingAddCustomTool: Bool = false
    @State private var isFetchingRemote: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                activeRulesetCard
                updateActionsSection
                versionHistorySection
                overridesSection
            }
            .padding(24)
        }
        .navigationTitle("Rulesets")
        .sheet(isPresented: $showingAddCustomTool) {
            AddCustomToolSheet(store: store)
        }
        .sheet(isPresented: Binding(
            get: { pendingDiffSummary != nil },
            set: { if !$0 { pendingDiffSummary = nil; pendingUpdateData = nil } }
        )) {
            if let summary = pendingDiffSummary, let data = pendingUpdateData {
                RulesetUpdatePreviewSheet(
                    store: store,
                    summary: summary,
                    data: data,
                    sourceURL: pendingUpdateSource
                )
            }
        }
    }

    private var activeRulesetCard: some View {
        let effective = store.effectiveRuleset
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Text("Active Ruleset v\(effective?.activeVersion ?? "-")")
                            .font(.title2.bold())
                        if effective?.isPinned == true {
                            StatusBadge(text: "Pinned (Rolled Back)", color: .orange)
                        } else {
                            StatusBadge(text: "Bundled v\(effective?.bundledVersion ?? "-")", color: .blue)
                        }
                    }
                    Text("Source: \(effective?.sourceDescription ?? "Built-in ruleset") • Updated: \(effective?.updatedAt ?? "-")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(effective?.tools.count ?? 0) tools • \(effective?.overrideCount ?? 0) overrides")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var updateActionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update & Distribution")
                .font(.title3.weight(.semibold))

            HStack(spacing: 10) {
                TextField("Remote Ruleset JSON URL (https://...)", text: $remoteURLString)
                    .textFieldStyle(.roundedBorder)

                Button {
                    fetchRemoteUpdate()
                } label: {
                    if isFetchingRemote {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check URL")
                    }
                }
                .disabled(remoteURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isFetchingRemote)
            }

            HStack(spacing: 12) {
                Button {
                    importLocalRuleset()
                } label: {
                    Label("Import JSON File...", systemImage: "square.and.arrow.down")
                }

                Button {
                    exportEffectiveRuleset()
                } label: {
                    Label("Export Effective Ruleset...", systemImage: "square.and.arrow.up")
                }

                Spacer()

                Button("Reset to Bundled") {
                    Task {
                        do {
                            try await store.resetRulesetToBundled()
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var versionHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ruleset Version History")
                .font(.title3.weight(.semibold))

            if store.rulesetHistory.isEmpty {
                Text("No previous ruleset versions archived yet. Installing an update archives the previous version automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.rulesetHistory) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("v\(entry.version)")
                                    .font(.headline)
                                Text("\(entry.installedAt.formatted(date: .abbreviated, time: .shortened)) • \(entry.sourceURL ?? "Local import")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Rollback") {
                                Task {
                                    do {
                                        try await store.rollbackRuleset(to: entry)
                                    } catch {
                                        store.errorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var overridesSection: some View {
        let tools = store.effectiveRuleset?.tools ?? []
        let customIds = Set(store.userOverrides.customTools.map(\.id))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tool Registry & Custom Overrides")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button {
                    showingAddCustomTool = true
                } label: {
                    Label("Add Custom Tool", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            VStack(spacing: 6) {
                ForEach(tools) { tool in
                    HStack(spacing: 12) {
                        ToolIconView(
                            toolId: tool.id,
                            provider: tool.provider,
                            fallbackSymbol: tool.symbolName,
                            size: 20
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(tool.name)
                                    .font(.subheadline.weight(.medium))
                                if customIds.contains(tool.id) {
                                    StatusBadge(text: "Custom", color: .purple)
                                }
                            }
                            Text("\(tool.provider) • \(tool.items.count) items • \(tool.detectPaths.first ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()

                        if customIds.contains(tool.id) {
                            Button(role: .destructive) {
                                Task { await store.removeCustomTool(id: tool.id) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }

                        Toggle("", isOn: Binding(
                            get: { tool.enabled },
                            set: { newValue in
                                Task { await store.toggleToolEnabled(toolId: tool.id, enabled: newValue) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - Actions

    private func importLocalRuleset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try PathUtilities.safeReadData(at: url)
            let summary = try store.rulesetManager.previewUpdate(from: data)
            pendingUpdateData = data
            pendingUpdateSource = url.lastPathComponent
            pendingDiffSummary = summary
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func fetchRemoteUpdate() {
        guard let url = URL(string: remoteURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            store.errorMessage = "Invalid URL."
            return
        }
        isFetchingRemote = true
        Task {
            defer { isFetchingRemote = false }
            do {
                let data = try await store.rulesetManager.fetchRemoteRuleset(url: url)
                let summary = try store.rulesetManager.previewUpdate(from: data)
                pendingUpdateData = data
                pendingUpdateSource = url.absoluteString
                pendingDiffSummary = summary
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func exportEffectiveRuleset() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "aienv-ruleset-v\(store.effectiveRuleset?.activeVersion ?? "1.0.0").json"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try store.rulesetManager.exportEffectiveRuleset()
            try data.write(to: url, options: .atomic)
            store.showToast("Exported ruleset to \(url.lastPathComponent)")
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
}

private struct RulesetUpdatePreviewSheet: View {
    @Bindable var store: AppStore
    let summary: RulesetDiffSummary
    let data: Data
    let sourceURL: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Preview Ruleset Update")
                .font(.title2.bold())

            HStack(spacing: 12) {
                Text("v\(summary.currentVersion) → v\(summary.incomingVersion)")
                    .font(.headline.monospaced())
                StatusBadge(
                    text: summary.isUpgrade ? "Upgrade" : "Version Change",
                    color: summary.isUpgrade ? .green : .orange
                )
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !summary.addedTools.isEmpty {
                        Text("Added Tools (\(summary.addedTools.count)):")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(summary.addedTools.joined(separator: ", "))
                            .font(.callout)
                    }
                    if !summary.updatedTools.isEmpty {
                        Text("Updated Tools (\(summary.updatedTools.count)):")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                        Text(summary.updatedTools.joined(separator: ", "))
                            .font(.callout)
                    }
                    if !summary.removedTools.isEmpty {
                        Text("Removed Tools (\(summary.removedTools.count)):")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(summary.removedTools.joined(separator: ", "))
                            .font(.callout)
                    }
                    if summary.addedTools.isEmpty && summary.updatedTools.isEmpty && summary.removedTools.isEmpty {
                        Text("Tool definitions are identical to the current active ruleset.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Install Ruleset") {
                    Task {
                        do {
                            try await store.installRuleset(data: data, sourceURL: sourceURL)
                            dismiss()
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 500, height: 380)
    }
}

private struct AddCustomToolSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var id: String = ""
    @State private var name: String = ""
    @State private var provider: String = ""
    @State private var category: ToolCategory = .cliAgent
    @State private var detectPath: String = ""
    @State private var configPath: String = ""
    @State private var format: ConfigFormat = .json
    @State private var kind: ConfigItemKind = .settings
    @State private var mcpKeyPath: String = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Custom AI Tool")
                .font(.title2.bold())

            Form {
                TextField("Tool ID (e.g. my-agent)", text: $id)
                TextField("Display Name", text: $name)
                TextField("Provider", text: $provider)
                Picker("Category", selection: $category) {
                    ForEach(ToolCategory.allCases) { cat in
                        Text(cat.displayName).tag(cat)
                    }
                }
                TextField("Detect Path (e.g. ~/.my-agent)", text: $detectPath)
                TextField("Primary Config File/Dir Path", text: $configPath)
                Picker("Format", selection: $format) {
                    ForEach(ConfigFormat.allCases, id: \.self) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                Picker("Kind", selection: $kind) {
                    ForEach(ConfigItemKind.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }
                TextField("Optional MCP Key Path (e.g. mcpServers)", text: $mcpKeyPath)
            }
            .formStyle(.grouped)

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Tool") {
                    saveTool()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
    }

    private func saveTool() {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanConfig = configPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetect = detectPath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanId.isEmpty, !cleanName.isEmpty, !cleanConfig.isEmpty else {
            errorMsg = "Tool ID, Display Name, and Config Path are required."
            return
        }

        let item = ConfigItemRule(
            id: "primary",
            label: "\(cleanName) Config",
            path: cleanConfig,
            kind: kind,
            format: format
        )

        var mcpExtractors: [MCPExtractorRule] = []
        let cleanMCP = mcpKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMCP.isEmpty && (format == .json || format == .toml) {
            mcpExtractors.append(MCPExtractorRule(itemId: "primary", format: format, keyPath: cleanMCP, writable: true))
        }

        let tool = ToolRule(
            id: cleanId,
            name: cleanName,
            provider: provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Custom" : provider,
            category: category,
            symbolName: "puzzlepiece.extension",
            detectPaths: [cleanDetect.isEmpty ? cleanConfig : cleanDetect],
            items: [item],
            mcpExtractors: mcpExtractors
        )

        Task {
            await store.addCustomTool(tool)
            dismiss()
        }
    }
}
