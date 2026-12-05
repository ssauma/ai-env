import AIEnvCore
import SwiftUI

enum CompareTab: String, CaseIterable, Identifiable {
    case settings = "Settings & Models"
    case mcp = "MCP Hub & Drift"
    case assets = "Skills & Rules"

    var id: String { rawValue }
}

struct CompareView: View {
    @Bindable var store: AppStore

    @State private var selectedTab: CompareTab = .mcp
    @State private var onlyDifferences: Bool = false
    @State private var searchText: String = ""

    @State private var editingMCPDraft: MCPServerDraft?
    @State private var editingMCPTargetTool: ScannedTool?
    @State private var isNewMCP: Bool = false
    @State private var inspectedMCPEntry: MCPServerEntry?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Group {
                switch selectedTab {
                case .settings:
                    settingsMatrixView
                case .mcp:
                    mcpMatrixView
                case .assets:
                    assetsMatrixView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Compare Providers")
        .sheet(isPresented: Binding(
            get: { editingMCPDraft != nil },
            set: { if !$0 { editingMCPDraft = nil; editingMCPTargetTool = nil } }
        )) {
            if let draft = editingMCPDraft {
                MCPEditorSheet(
                    store: store,
                    initialDraft: draft,
                    initialTargetTool: editingMCPTargetTool,
                    isNew: isNewMCP
                )
            }
        }
        .sheet(item: $inspectedMCPEntry) { entry in
            MCPInspectSheet(
                store: store,
                entry: entry,
                onEdit: { targetTool in
                    inspectedMCPEntry = nil
                    editingMCPTargetTool = targetTool
                    editingMCPDraft = MCPServerDraft(from: entry)
                    isNewMCP = false
                }
            )
        }
    }

    private var headerBar: some View {
        HStack(spacing: 14) {
            Picker("Compare Mode", selection: $selectedTab) {
                ForEach(CompareTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 440)

            Spacer()

            if selectedTab != .settings {
                TextField("Filter name...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }

            Toggle("Only Differences", isOn: $onlyDifferences)
                .toggleStyle(.switch)

            if selectedTab == .mcp {
                Button {
                    let firstWritable = writableMCPTools.first
                    editingMCPTargetTool = firstWritable
                    editingMCPDraft = MCPServerDraft(name: "")
                    isNewMCP = true
                } label: {
                    Label("Add MCP Server", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(writableMCPTools.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var writableMCPTools: [ScannedTool] {
        (store.scanResult?.installedTools ?? []).filter { tool in
            tool.rule.mcpExtractors.contains(where: \.writable)
        }
    }

    // MARK: - Settings Matrix

    private var settingsMatrixView: some View {
        let matrix = store.settingsMatrix
        let rows = onlyDifferences ? matrix.rows.filter(\.hasDifference) : matrix.rows

        return Group {
            if matrix.columns.isEmpty || rows.isEmpty {
                ContentUnavailableView(
                    onlyDifferences ? "No Differences Detected" : "No Comparable Settings",
                    systemImage: "slider.horizontal.3",
                    description: Text(onlyDifferences
                        ? "All comparable fields match across detected providers."
                        : "Scan your local environment to compare provider models and policies.")
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Setting")
                                .font(.headline)
                                .frame(width: 165, alignment: .leading)
                            Text("Status")
                                .font(.headline)
                                .frame(width: 85, alignment: .leading)
                            ForEach(matrix.columns) { col in
                                Button {
                                    store.openTool(col.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            ToolIconView(
                                                toolId: col.id,
                                                provider: col.provider,
                                                fallbackSymbol: col.symbolName,
                                                size: 18
                                            )
                                            Text(col.name)
                                                .font(.headline)
                                                .lineLimit(1)
                                        }
                                        Text(col.provider)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 175, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                            Text("Unify / Apply")
                                .font(.headline)
                                .frame(width: 145, alignment: .leading)
                        }
                        .padding(.bottom, 4)

                        Divider()

                        ForEach(rows) { row in
                            GridRow {
                                HStack(spacing: 6) {
                                    if row.hasDifference {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color.orange)
                                            .frame(width: 4, height: 18)
                                    }
                                    Text(row.label)
                                        .font(.subheadline.weight(.medium))
                                }
                                .frame(width: 165, alignment: .leading)

                                StatusBadge(
                                    text: row.hasDifference ? "Differs" : "Aligned",
                                    color: row.hasDifference ? .orange : .green
                                )
                                .frame(width: 85, alignment: .leading)

                                ForEach(matrix.columns) { col in
                                    let val = row.valuesByToolId[col.id]
                                    Text(val ?? "—")
                                        .font(val == nil ? .body : .callout.monospaced())
                                        .foregroundStyle(val == nil ? .tertiary : (row.hasDifference ? .primary : .secondary))
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, row.hasDifference && val != nil ? 6 : 0)
                                        .padding(.vertical, row.hasDifference && val != nil ? 3 : 0)
                                        .background(row.hasDifference && val != nil ? Color.orange.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                        .frame(width: 175, alignment: .leading)
                                }

                                settingsRowActionView(row: row, columns: matrix.columns)
                                    .frame(width: 145, alignment: .leading)
                            }
                            .padding(.vertical, 6)
                            .background(row.hasDifference ? Color.orange.opacity(0.05) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            Divider()
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    // MARK: - MCP Hub & Drift Matrix

    private var mcpMatrixView: some View {
        let matrix = store.mcpMatrix
        let filteredRows = matrix.rows.filter { row in
            if onlyDifferences && !row.hasDrift { return false }
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                return row.serverName.localizedCaseInsensitiveContains(searchText)
            }
            return true
        }

        return Group {
            if matrix.columns.isEmpty || filteredRows.isEmpty {
                ContentUnavailableView(
                    "No MCP Servers Match",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text(onlyDifferences
                        ? "All MCP servers are synchronized across your MCP-capable tools."
                        : "Add an MCP server or rescan your tools to inspect MCP configurations.")
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("MCP Server")
                                .font(.headline)
                                .frame(width: 180, alignment: .leading)
                            Text("Sync Status")
                                .font(.headline)
                                .frame(width: 105, alignment: .leading)
                            ForEach(matrix.columns) { col in
                                Button {
                                    store.openTool(col.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            ToolIconView(
                                                toolId: col.id,
                                                provider: col.provider,
                                                fallbackSymbol: col.symbolName,
                                                size: 18
                                            )
                                            Text(col.name)
                                                .font(.headline)
                                                .lineLimit(1)
                                        }
                                        Text(col.provider)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 170, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                            Text("Sync All")
                                .font(.headline)
                                .frame(width: 130, alignment: .leading)
                        }
                        .padding(.bottom, 4)

                        Divider()

                        ForEach(filteredRows) { row in
                            let rowBg: Color = row.hasConfigConflict
                                ? Color.red.opacity(0.06)
                                : (row.isPartialCoverage ? Color.orange.opacity(0.05) : Color.clear)

                            GridRow {
                                Text(row.serverName)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .frame(width: 180, alignment: .leading)

                                Group {
                                    if row.hasConfigConflict {
                                        StatusBadge(text: "Conflict", color: .red)
                                    } else if row.isPartialCoverage {
                                        StatusBadge(text: "Partial", color: .orange)
                                    } else {
                                        StatusBadge(text: "Synced", color: .green)
                                    }
                                }
                                .frame(width: 105, alignment: .leading)

                                ForEach(matrix.columns) { col in
                                    mcpCellView(row: row, column: col)
                                        .frame(width: 170, alignment: .leading)
                                }

                                mcpRowSyncAction(row: row, columns: matrix.columns)
                                    .frame(width: 130, alignment: .leading)
                            }
                            .padding(.vertical, 6)
                            .background(rowBg, in: RoundedRectangle(cornerRadius: 6))
                            Divider()
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    @ViewBuilder
    private func mcpCellView(row: MCPComparisonRow, column: ComparisonToolColumn) -> some View {
        let state = row.cellsByToolId[column.id] ?? .missing
        let targetTool = store.scanResult?.tools.first { $0.id == column.id }
        let sampleEntry = row.cellsByToolId.values.compactMap(\.entry).first
        let brokenReason = store.brokenMCPReason(toolId: column.id, serverName: row.serverName)

        switch state {
        case let .present(entry):
            HStack(spacing: 6) {
                Button {
                    inspectedMCPEntry = entry
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: brokenReason != nil ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                            .foregroundStyle(brokenReason != nil ? .red : .green)
                        Text(entry.command ?? entry.url ?? entry.transport)
                            .font(.caption.monospaced())
                            .foregroundStyle(brokenReason != nil ? .red : .primary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .help(brokenReason ?? "Inspect or copy \(entry.name) from \(column.name)")

                if let targetTool, targetTool.rule.mcpExtractors.contains(where: \.writable) {
                    Menu {
                        Button("Inspect Details") { inspectedMCPEntry = entry }
                        Button("Edit in \(column.name)") {
                            editingMCPTargetTool = targetTool
                            editingMCPDraft = MCPServerDraft(from: entry)
                            isNewMCP = false
                        }
                        Menu("Copy to Tool...") {
                            ForEach(writableMCPTools.filter { $0.id != column.id }) { dest in
                                Button(dest.rule.name) {
                                    Task {
                                        do {
                                            try await store.copyMCPServer(entry, to: dest)
                                        } catch {
                                            store.errorMessage = error.localizedDescription
                                        }
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Delete from \(column.name)", role: .destructive) {
                            Task {
                                do {
                                    try await store.deleteMCPServer(named: entry.name, from: targetTool)
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 22)
                }
            }

        case let .disabled(entry):
            HStack(spacing: 6) {
                Button {
                    inspectedMCPEntry = entry
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pause.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Disabled")
                            .font(.caption)
                    }
                }
                .buttonStyle(.plain)
            }

        case .missing:
            if let targetTool,
               targetTool.rule.mcpExtractors.contains(where: \.writable),
               let sampleEntry {
                Button {
                    Task {
                        do {
                            try await store.copyMCPServer(sampleEntry, to: targetTool)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Copy Here", systemImage: "plus.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Copy '\(sampleEntry.name)' from \(sampleEntry.toolName) into \(column.name)")
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Skills & Rules Matrix

    private var assetsMatrixView: some View {
        let matrix = store.assetMatrix
        let filteredRows = matrix.rows.filter { row in
            if onlyDifferences && !row.hasDrift { return false }
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                return row.assetName.localizedCaseInsensitiveContains(searchText)
            }
            return true
        }
        let dupCount = store.centralizationReport.identicalDuplicateCount + store.centralizationReport.divergedDuplicateCount

        return Group {
            if matrix.columns.isEmpty || filteredRows.isEmpty {
                ContentUnavailableView(
                    "No Skills or Rules Match",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("No matching skills, rules, agents, or hooks found.")
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 12) {
                        if dupCount > 0 {
                            HStack(spacing: 12) {
                                Image(systemName: "square.stack.3d.down.right")
                                    .foregroundStyle(.orange)
                                Text("\(dupCount) asset(s) have duplicate local copies across tools.")
                                    .font(.callout.weight(.medium))
                                Spacer()
                                if store.centralizationReport.identicalDuplicateCount > 0 {
                                    Button("Centralize Identical (\(store.centralizationReport.identicalDuplicateCount))") {
                                        Task {
                                            do {
                                                try await store.centralizeAllIdenticalDuplicates()
                                            } catch {
                                                store.errorMessage = error.localizedDescription
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                Button("Open Centralize View") {
                                    store.selectedSection = .scopes
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }

                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                            GridRow {
                                Text("Asset")
                                    .font(.headline)
                                    .frame(width: 200, alignment: .leading)
                                Text("Kind")
                                    .font(.headline)
                                    .frame(width: 75, alignment: .leading)
                                ForEach(matrix.columns) { col in
                                    Button {
                                        store.openTool(col.id)
                                    } label: {
                                        Text(col.name)
                                            .font(.headline)
                                            .frame(width: 135, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text("Action")
                                    .font(.headline)
                                    .frame(width: 120, alignment: .leading)
                            }
                            .padding(.bottom, 4)

                            Divider()

                            ForEach(filteredRows) { row in
                                GridRow {
                                    Text(row.assetName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .frame(width: 200, alignment: .leading)

                                    Text(row.kind.displayName)
                                        .font(.caption)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                        .frame(width: 75, alignment: .leading)

                                    ForEach(matrix.columns) { col in
                                        assetCellView(row: row, column: col)
                                            .frame(width: 135, alignment: .leading)
                                    }

                                    assetRowActionView(row: row, columns: matrix.columns)
                                        .frame(width: 120, alignment: .leading)
                                }
                                .padding(.vertical, 4)
                                .background(row.hasDrift ? Color.orange.opacity(0.04) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                Divider()
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    @ViewBuilder
    private func assetCellView(row: AssetComparisonRow, column: ComparisonToolColumn) -> some View {
        let state = row.cellsByToolId[column.id] ?? .missing
        switch state {
        case let .linked(target):
            StatusBadge(text: "Symlink", color: .blue)
                .help("Symlink -> \(target)")
        case .localCopy:
            StatusBadge(text: "Local", color: .teal)
        case let .brokenLink(target):
            StatusBadge(text: "Broken", color: .red)
                .help("Broken symlink -> \(target)")
        case .missing:
            if row.kind == .skills,
               column.id != "shared-agents",
               let tool = store.scanResult?.tools.first(where: { $0.id == column.id }),
               tool.items.contains(where: { $0.rule.kind == .skills && $0.rule.format == .directory }) {
                Button {
                    Task {
                        do {
                            try await store.linkAssetToTool(assetName: row.assetName, targetToolId: column.id)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Link", systemImage: "link.badge.plus")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Provider Sync Action Helpers

    @ViewBuilder
    private func settingsRowActionView(row: SettingsComparisonRow, columns: [ComparisonToolColumn]) -> some View {
        if row.id == "global-instructions" {
            let sourceTools = (store.scanResult?.installedTools ?? []).filter { tool in
                tool.items.contains { $0.rule.kind == .rules && $0.rule.format == .markdown && $0.exists }
            }
            let allInstructionToolIds = (store.scanResult?.installedTools ?? []).filter { tool in
                tool.items.contains { $0.rule.kind == .rules && $0.rule.format == .markdown }
            }.map(\.id)

            if !sourceTools.isEmpty && allInstructionToolIds.count > 1 {
                Menu("Unify...") {
                    ForEach(sourceTools) { src in
                        Button("Copy \(src.rule.name) to All") {
                            Task {
                                do {
                                    try await store.syncGlobalInstructions(from: src.id, to: allInstructionToolIds, useSymlink: false)
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        }
                        Button("Symlink All to ~/.agents via \(src.rule.name)") {
                            Task {
                                do {
                                    try await store.syncGlobalInstructions(from: src.id, to: allInstructionToolIds, useSymlink: true)
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        }
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
            } else {
                Text("—").foregroundStyle(.tertiary)
            }
        } else if let field = SummaryField(rawValue: row.id) {
            let toolsWithExtractor = (store.scanResult?.installedTools ?? []).filter {
                $0.rule.summaryExtractors.contains { $0.field == field }
            }
            let sourceCandidates = toolsWithExtractor.compactMap { tool -> (tool: ScannedTool, value: ConfigValue, display: String)? in
                guard let ext = tool.rule.summaryExtractors.first(where: { $0.field == field }),
                      let val = tool.item(withId: ext.itemId)?.parsedValue?.value(atKeyPath: ext.keyPath) else {
                    return nil
                }
                return (tool, val, val.displayString)
            }

            if sourceCandidates.isEmpty || toolsWithExtractor.count < 2 {
                Text("—").foregroundStyle(.tertiary)
            } else if !row.hasDifference {
                Label("Aligned", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                Menu("Apply All...") {
                    ForEach(sourceCandidates, id: \.tool.id) { cand in
                        Button("Use \(cand.tool.rule.name): \(cand.display)") {
                            let targetIds = toolsWithExtractor.map(\.id)
                            Task {
                                do {
                                    try await store.syncSettingAcrossTools(field: field, value: cand.value, targetToolIds: targetIds)
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        }
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
            }
        } else {
            Text("—").foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func mcpRowSyncAction(row: MCPComparisonRow, columns: [ComparisonToolColumn]) -> some View {
        let entries = row.cellsByToolId.values.compactMap(\.entry)
        if row.hasConfigConflict {
            Menu("Use Source...") {
                ForEach(entries) { entry in
                    Button("Use \(entry.toolName) for All") {
                        Task {
                            do {
                                try await store.syncMCPServerToAllWritableTools(entry)
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
        } else if row.isPartialCoverage, let sample = entries.first {
            Button {
                Task {
                    do {
                        try await store.syncMCPServerToAllWritableTools(sample)
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
            } label: {
                Label("Add to All", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Label("Synced", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        }
    }

    @ViewBuilder
    private func assetRowActionView(row: AssetComparisonRow, columns: [ComparisonToolColumn]) -> some View {
        if row.kind == .skills, let candidate = store.centralizationReport.candidate(named: row.assetName) {
            switch candidate.status {
            case .identicalDuplicates, .hasBrokenLinks:
                Button("Centralize") {
                    let src = candidate.recommendedSourceToolId ?? candidate.localCopyLocations.first?.toolId ?? "shared-agents"
                    let targets = candidate.locations.filter { $0.toolId != "shared-agents" }.map(\.toolId)
                    Task {
                        do {
                            try await store.centralizeAsset(assetName: row.assetName, sourceToolId: src, targetToolIds: targets)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

            case .divergedDuplicates:
                Button("Resolve...") {
                    store.selectedSection = .scopes
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)

            case .singleLocalCopy, .partialSymlinkCoverage:
                Button("Link All") {
                    let src = candidate.hubHasCopy ? "shared-agents" : (candidate.recommendedSourceToolId ?? "shared-agents")
                    let allTargets = store.centralizationReport.skillCapableTools
                        .map(\.id)
                        .filter { $0 != "shared-agents" }
                    Task {
                        do {
                            try await store.centralizeAsset(assetName: row.assetName, sourceToolId: src, targetToolIds: allTargets)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

            case .centralized:
                Label("Synced", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        } else {
            Text("—").foregroundStyle(.tertiary)
        }
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

private struct MCPInspectSheet: View {
    @Bindable var store: AppStore
    let entry: MCPServerEntry
    let onEdit: (ScannedTool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var revealEnvSecrets: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(.title2.bold())
                    Text("\(entry.toolName) • \(entry.sourcePath)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusBadge(text: entry.disabled ? "Disabled" : entry.transport.uppercased(), color: entry.disabled ? .orange : .green)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                if let cmd = entry.command {
                    GridRow {
                        Text("Command").foregroundStyle(.secondary)
                        Text(cmd).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
                if !entry.args.isEmpty {
                    GridRow {
                        Text("Args").foregroundStyle(.secondary)
                        Text(entry.args.joined(separator: " ")).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
                if let url = entry.url {
                    GridRow {
                        Text("URL").foregroundStyle(.secondary)
                        Text(url).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            }

            if !entry.env.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Environment Variables")
                            .font(.headline)
                        Spacer()
                        Toggle("Reveal Secrets", isOn: $revealEnvSecrets)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    ForEach(entry.env.keys.sorted(), id: \.self) { key in
                        let rawVal = entry.env[key] ?? ""
                        let isSecret = SecretRedactor.isSensitiveKey(key) || SecretRedactor.looksLikeSecretValue(rawVal)
                        HStack {
                            Text(key).font(.caption.monospaced()).fontWeight(.medium)
                            Spacer()
                            Text(isSecret && !revealEnvSecrets ? "••••••••••••" : rawVal)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }

            Spacer()

            HStack {
                if let tool = store.scanResult?.tools.first(where: { $0.id == entry.toolId }),
                   tool.rule.mcpExtractors.contains(where: \.writable) {
                    Button("Edit Server") {
                        onEdit(tool)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 420)
    }
}

private struct MCPEditorSheet: View {
    @Bindable var store: AppStore
    @State var draft: MCPServerDraft
    @State var selectedToolId: String
    let isNew: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var argsText: String
    @State private var envText: String
    @State private var errorMsg: String?

    init(store: AppStore, initialDraft: MCPServerDraft, initialTargetTool: ScannedTool?, isNew: Bool) {
        self.store = store
        self._draft = State(initialValue: initialDraft)
        let defaultId = initialTargetTool?.id
            ?? store.scanResult?.installedTools.first(where: { $0.rule.mcpExtractors.contains(where: \.writable) })?.id
            ?? ""
        self._selectedToolId = State(initialValue: defaultId)
        self.isNew = isNew
        self._argsText = State(initialValue: initialDraft.args.joined(separator: " "))
        let envLines = initialDraft.env.keys.sorted().map { "\($0)=\(initialDraft.env[$0] ?? "")" }.joined(separator: "\n")
        self._envText = State(initialValue: envLines)
    }

    private var writableTools: [ScannedTool] {
        (store.scanResult?.installedTools ?? []).filter { $0.rule.mcpExtractors.contains(where: \.writable) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add MCP Server" : "Edit MCP Server")
                .font(.title2.bold())

            Form {
                if isNew {
                    Picker("Target Tool", selection: $selectedToolId) {
                        ForEach(writableTools) { tool in
                            Text(tool.rule.name).tag(tool.id)
                        }
                    }
                }

                TextField("Server Name", text: $draft.name)
                    .disabled(!isNew)

                Picker("Transport", selection: $draft.transport) {
                    Text("stdio").tag("stdio")
                    Text("http").tag("http")
                    Text("sse").tag("sse")
                }

                if draft.transport == "stdio" {
                    TextField("Command (e.g. npx)", text: $draft.command)
                    TextField("Args (space-separated)", text: $argsText)
                } else {
                    TextField("Server URL", text: $draft.url)
                }

                Toggle("Disabled", isOn: $draft.disabled)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Env Vars (KEY=VALUE per line)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $envText)
                        .font(.caption.monospaced())
                        .frame(height: 85)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                }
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
                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 480)
    }

    private func save() {
        guard let targetTool = writableTools.first(where: { $0.id == selectedToolId }) else {
            errorMsg = "Select a target tool."
            return
        }
        var updated = draft
        updated.args = argsText.split(whereSeparator: \.isWhitespace).map(String.init)
        var parsedEnv: [String: String] = [:]
        for line in envText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let eq = trimmed.firstIndex(of: "=") else { continue }
            let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { parsedEnv[k] = v }
        }
        updated.env = parsedEnv

        Task {
            do {
                try await store.upsertMCPServer(updated, into: targetTool)
                dismiss()
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }
}
