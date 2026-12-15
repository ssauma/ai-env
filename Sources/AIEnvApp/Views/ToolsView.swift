import AIEnvCore
import SwiftUI

struct ToolsView: View {
    @Bindable var store: AppStore

    @State private var searchText: String = ""
    @State private var categoryFilter: ToolCategory?
    @State private var installedOnly: Bool = true
    @State private var selectedItemId: String?

    @State private var hideVolatileKeys: Bool = true
    @State private var revealSecrets: Bool = false
    @State private var editingItem: ScannedItem?

    private var filteredTools: [ScannedTool] {
        (store.scanResult?.tools ?? []).filter { tool in
            if installedOnly && !tool.isInstalled { return false }
            if let categoryFilter, tool.rule.category != categoryFilter { return false }
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                let q = searchText.trimmingCharacters(in: .whitespaces)
                return tool.rule.name.localizedCaseInsensitiveContains(q)
                    || tool.rule.provider.localizedCaseInsensitiveContains(q)
            }
            return true
        }
    }

    private var selectedTool: ScannedTool? {
        if let id = store.selectedToolId,
           let match = filteredTools.first(where: { $0.id == id }) ?? store.scanResult?.tools.first(where: { $0.id == id }) {
            return match
        }
        return filteredTools.first
    }

    private var selectedItem: ScannedItem? {
        guard let tool = selectedTool else { return nil }
        if let selectedItemId, let found = tool.items.first(where: { $0.id == selectedItemId }) {
            return found
        }
        return tool.items.first(where: \.exists) ?? tool.items.first
    }

    var body: some View {
        HSplitView {
            toolListPane
                .frame(minWidth: 180, idealWidth: 240, maxWidth: 320)
            toolDetailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Tools")
        .sheet(item: $editingItem) { item in
            ConfigEditorSheet(store: store, item: item)
        }
        .onChange(of: store.selectedToolId) { _, _ in
            selectedItemId = nil
        }
    }

    private var toolListPane: some View {
        VStack(spacing: 10) {
            VStack(spacing: 8) {
                TextField("Search tool or provider...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Picker("Category", selection: $categoryFilter) {
                        Text("All").tag(ToolCategory?.none)
                        ForEach(ToolCategory.allCases) { cat in
                            Text(cat.displayName).tag(ToolCategory?.some(cat))
                        }
                    }
                    .labelsHidden()

                    Spacer()

                    Toggle("Installed", isOn: $installedOnly)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            .padding([.horizontal, .top], 12)

            List(filteredTools, selection: $store.selectedToolId) { tool in
                HStack(spacing: 10) {
                    ToolIconView(
                        toolId: tool.id,
                        provider: tool.rule.provider,
                        fallbackSymbol: tool.rule.symbolName,
                        size: 24
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.rule.name)
                            .font(.subheadline.weight(.medium))
                        Text("\(tool.rule.provider) • \(tool.rule.category.displayName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if tool.errorCount > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    } else if tool.isInstalled {
                        Text("\(tool.existingItemCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not found")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 3)
                .tag(tool.id)
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private var toolDetailPane: some View {
        if let tool = selectedTool {
            VStack(alignment: .leading, spacing: 0) {
                toolHeader(tool)
                Divider()
                HSplitView {
                    itemsListPane(tool)
                        .frame(minWidth: 180, idealWidth: 230, maxWidth: 320)
                    itemInspectorPane(tool: tool, item: selectedItem)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            ContentUnavailableView(
                "Select an AI Tool",
                systemImage: "wrench.and.screwdriver",
                description: Text("Choose a tool from the list to inspect or edit its configuration.")
            )
        }
    }

    private func toolHeader(_ tool: ScannedTool) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ToolIconView(
                toolId: tool.id,
                provider: tool.rule.provider,
                fallbackSymbol: tool.rule.symbolName,
                size: 42
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(tool.rule.name)
                        .font(.title2.bold())
                    StatusBadge(
                        text: tool.isInstalled ? "Detected" : "Not Installed",
                        color: tool.isInstalled ? .green : .secondary
                    )
                }
                Text("\(tool.rule.provider) • \(tool.rule.notes ?? tool.rule.category.displayName)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            if let firstPath = tool.detectedPaths.first ?? tool.items.first(where: \.exists)?.rule.path {
                Button {
                    let url = PathUtilities.expandTilde(firstPath, homeDirectory: store.scanner.homeDirectory)
                    store.revealInFinder(url)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(18)
    }

    private func itemsListPane(_ tool: ScannedTool) -> some View {
        List(tool.items, selection: Binding<String?>(
            get: { selectedItem?.id },
            set: { selectedItemId = $0 }
        )) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.rule.label)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    itemStatusBadge(item)
                }
                Text(item.rule.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 3)
            .tag(item.id)
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func itemStatusBadge(_ item: ScannedItem) -> some View {
        if item.parseError != nil || item.symlinkInfo.isBroken {
            StatusBadge(text: "Error", color: .red)
        } else if item.symlinkInfo.isSymlink {
            StatusBadge(text: "Symlink", color: .blue)
        } else if !item.exists {
            StatusBadge(text: "Missing", color: .secondary)
        } else if item.isDirectory {
            StatusBadge(text: "\(item.children.count)", color: .teal)
        } else {
            let formatLabel = (item.rule.format == .json && item.rule.allowJSONC)
                ? "JSONC"
                : item.rule.format.rawValue.uppercased()
            StatusBadge(text: formatLabel, color: .green)
        }
    }

    @ViewBuilder
    private func itemInspectorPane(tool: ScannedTool, item: ScannedItem?) -> some View {
        if let item {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.rule.label)
                            .font(.headline)
                        Text(item.rule.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()

                    if item.exists {
                        Button {
                            store.revealInFinder(item.resolvedURL)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("Reveal in Finder")
                    }

                    if !item.isDirectory {
                        Button {
                            editingItem = item
                        } label: {
                            Label(item.exists ? "Edit" : "Create", systemImage: "pencil")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if let err = item.parseError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.callout)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                if item.isDirectory {
                    directoryInspector(item)
                } else if !item.exists {
                    ContentUnavailableView(
                        "File Not Created",
                        systemImage: "doc.badge.plus",
                        description: Text("This configuration file does not exist yet. Click Create to add it.")
                    )
                } else if let parsed = item.parsedValue {
                    structuredValueInspector(tool: tool, item: item, value: parsed)
                } else {
                    plainTextPreview(item)
                }
            }
            .padding(16)
        } else {
            ContentUnavailableView(
                "Select a Config Item",
                systemImage: "doc.text",
                description: Text("Choose a configuration item on the left to inspect its contents.")
            )
        }
    }

    private func directoryInspector(_ item: ScannedItem) -> some View {
        Group {
            if item.children.isEmpty {
                ContentUnavailableView(
                    "Empty Directory",
                    systemImage: "folder",
                    description: Text("No non-excluded entries found in \(item.rule.path).")
                )
            } else {
                List(item.children) { child in
                    HStack(spacing: 10) {
                        Image(systemName: child.isDirectory ? "folder.fill" : "doc.text")
                            .foregroundStyle(child.symlinkInfo.isBroken ? .red : (child.isDirectory ? .blue : .secondary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(child.name)
                                .font(.callout.weight(.medium))
                            if let target = child.symlinkInfo.target {
                                Text("→ \(target)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(child.symlinkInfo.isBroken ? .red : .blue)
                            }
                        }
                        Spacer()
                        if child.symlinkInfo.isBroken {
                            StatusBadge(text: "Broken Link", color: .red)
                        } else if child.symlinkInfo.isSymlink {
                            StatusBadge(text: "Symlink", color: .blue)
                        } else if !child.isDirectory {
                            Text(ByteCountFormatter.string(fromByteCount: child.size, countStyle: .file))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            store.revealInFinder(child.resolvedURL)
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }

    private func structuredValueInspector(tool: ScannedTool, item: ScannedItem, value: ConfigValue) -> some View {
        let pairs = value.flattenedKeyValues().filter { pair in
            if hideVolatileKeys && !item.rule.volatileKeys.isEmpty {
                let topKey = pair.path.split(separator: ".").first.map(String.init) ?? pair.path
                if PathUtilities.matchesAnyPattern(topKey, patterns: item.rule.volatileKeys)
                    || PathUtilities.matchesAnyPattern(pair.path, patterns: item.rule.volatileKeys) {
                    return false
                }
            }
            return true
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                if !item.rule.volatileKeys.isEmpty {
                    Toggle("Hide Cache / Volatile Keys", isOn: $hideVolatileKeys)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Toggle("Reveal Secrets", isOn: $revealSecrets)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Text("\(pairs.count) entries")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            List(pairs, id: \.path) { pair in
                let keyName = pair.path.split(separator: ".").last.map(String.init) ?? pair.path
                let rawDisplay = pair.value.displayString
                let isSecret = SecretRedactor.isSensitiveKey(
                    keyName,
                    path: pair.path,
                    extraPatterns: tool.rule.secretRules.sensitiveKeyPatterns
                ) || SecretRedactor.looksLikeSecretValue(rawDisplay)

                HStack(alignment: .top, spacing: 12) {
                    Text(pair.path)
                        .font(.caption.monospaced())
                        .fontWeight(.medium)
                        .frame(minWidth: 220, maxWidth: 320, alignment: .leading)
                        .textSelection(.enabled)

                    Spacer()

                    Text(isSecret && !revealSecrets ? "••••••••••••" : rawDisplay)
                        .font(.caption.monospaced())
                        .foregroundStyle(isSecret ? .orange : .secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset)
        }
    }

    private func plainTextPreview(_ item: ScannedItem) -> some View {
        let previewText = (try? PathUtilities.safeReadString(at: item.resolvedURL)) ?? "(Binary, oversized, or unreadable content)"
        return ScrollView {
            Text(previewText)
                .font(.caption.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(12)
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
    }
}
