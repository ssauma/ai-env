import AIEnvCore
import SwiftUI

struct OverviewView: View {
    @Bindable var store: AppStore

    private var scan: ScanResult? { store.scanResult }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                if !store.recentChanges.isEmpty {
                    recentChangesBanner
                }
                kpiCardsSection
                healthSummarySection
                providerGridSection
            }
            .padding(24)
        }
        .navigationTitle("Overview")
    }

    private var headerSection: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                headerTitleBlock
                Spacer(minLength: 16)
                headerActionButtons
            }

            VStack(alignment: .leading, spacing: 12) {
                headerTitleBlock
                headerActionButtons
            }
        }
    }

    private var headerTitleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AI Environment")
                .font(.largeTitle.bold())
            Text("Monitor global tools, inspect project harnesses, compare provider drift, and manage backups.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerActionButtons: some View {
        HStack(spacing: 10) {
            Button {
                store.openProject(tab: .structure)
            } label: {
                Label("Projects", systemImage: "folder.badge.gearshape")
            }
            .buttonStyle(.bordered)
            .fixedSize()

            Button {
                store.openCompare(tab: .mcp)
            } label: {
                Label("Compare & Sync", systemImage: "rectangle.split.3x1")
            }
            .buttonStyle(.bordered)
            .fixedSize()

            Button {
                store.openCleanup(subTab: .diagnostics)
            } label: {
                Label("Cleanup & Instructions", systemImage: "shield.checkered")
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
        }
    }

    private var recentChangesBanner: some View {
        let actionable = store.recentChanges.filter { $0.changeType != .removed }
        let itemsToAssess = actionable.isEmpty ? store.recentChanges : actionable

        return HStack(spacing: 12) {
            Image(systemName: "bolt.badge.clock.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Watcher detected \(store.recentChanges.count) recent configuration change(s)")
                    .font(.headline)
                Text(store.recentChanges.prefix(3).map { "\($0.toolName): \($0.name)" }.joined(separator: " • "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Dismiss") {
                store.dismissRecentChanges()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                Task { await store.assessDetectedChanges(itemsToAssess) }
            } label: {
                Label("Audit Changes", systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.detectedCLIs.isEmpty || store.isAssessing)
        }
        .padding(14)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    private var kpiCardsSection: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                kpiCardsContent(compactRow: false)
            }

            VStack(spacing: 10) {
                kpiCardsContent(compactRow: true)
            }
        }
    }

    @ViewBuilder
    private func kpiCardsContent(compactRow: Bool) -> some View {
        let detectedCount = scan?.installedTools.count ?? 0
        let totalRulesetCount = scan?.tools.count ?? 0
        let mcpCount = (scan?.mcpServers.count ?? 0) + store.projectScopeResult.totalProjectMCPs
        let mcpUniqueCount = Set((scan?.mcpServers.map(\.name) ?? []) + store.projectScopeResult.projects.flatMap(\.mcpServers).map(\.name)).count
        let dupCount = store.centralizationReport.identicalDuplicateCount + store.centralizationReport.divergedDuplicateCount
        let activeProjects = store.projectScopeResult.activeProjects.count
        let totalProjects = store.projectScopeResult.projects.count
        let projectIssues = store.projectScopeResult.projects.filter(\.hasConflictsOrErrors).count
        let latestSnap = store.snapshots.first

        let items: [KPIItem] = [
            KPIItem(
                id: "projects",
                title: "Projects",
                value: "\(activeProjects) / \(totalProjects)",
                subtitle: projectIssues == 0 ? "All projects clean" : "\(projectIssues) need attention",
                symbol: "folder.badge.gearshape",
                tint: projectIssues == 0 ? .blue : .orange,
                action: { store.openProject(tab: .structure) }
            ),
            KPIItem(
                id: "tools",
                title: "Detected Tools",
                value: "\(detectedCount) / \(totalRulesetCount)",
                subtitle: "\(store.instructionInventory.documents.count) global instruction docs",
                symbol: "cpu",
                tint: .indigo,
                action: {
                    store.selectedEnvironmentTab = .tools
                    store.selectedSection = .environment
                }
            ),
            KPIItem(
                id: "mcp",
                title: "MCP Servers",
                value: "\(mcpUniqueCount)",
                subtitle: "\(mcpCount) User + Project entries",
                symbol: "point.3.connected.trianglepath.dotted",
                tint: .purple,
                action: { store.openCompare(tab: .mcp) }
            ),
            KPIItem(
                id: "duplicates",
                title: "Skill Duplicates",
                value: "\(dupCount)",
                subtitle: dupCount == 0 ? "All centralized" : "Review in Cleanup",
                symbol: "square.stack.3d.down.right",
                tint: dupCount == 0 ? .teal : .orange,
                action: { store.openCleanup(subTab: .centralize) }
            ),
            KPIItem(
                id: "backups",
                title: "Backups",
                value: "\(store.snapshots.count)",
                subtitle: latestSnap.map { "Latest: \($0.manifest.label)" } ?? "No snapshots yet",
                symbol: "externaldrive",
                tint: .green,
                action: { store.openSettings(.backups) }
            )
        ]

        ForEach(items) { item in
            KPICard(
                title: item.title,
                value: item.value,
                subtitle: item.subtitle,
                symbol: item.symbol,
                tint: item.tint,
                compactRow: compactRow
            )
            .frame(minWidth: compactRow ? nil : 142, maxWidth: .infinity)
            .onTapGesture(perform: item.action)
        }
    }

    private var healthSummarySection: some View {
        let userIssues = store.userDiagnostics
        let projectIssues = store.projectScopeResult.diagnostics
        let totalIssues = userIssues.count + projectIssues.count
        let staleProjects = store.projectScopeResult.staleProjects.count
        let dupCount = store.centralizationReport.identicalDuplicateCount + store.centralizationReport.divergedDuplicateCount

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Environment Health Summary")
                    .font(.title3.weight(.semibold))
                Spacer()
                if !projectIssues.isEmpty || staleProjects > 0 {
                    Button("Inspect Projects") {
                        let firstProblem = store.projectScopeResult.projects.first(where: \.hasConflictsOrErrors)
                        store.openProject(firstProblem?.path, tab: .assess)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Open Cleanup & Instructions") {
                    store.openCleanup(subTab: userIssues.isEmpty && dupCount > 0 ? .centralize : .diagnostics)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if totalIssues == 0 && dupCount == 0 {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("No syntax errors, broken symlinks, broken MCPs, stale project entries, or duplicate skills detected.")
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        StatusBadge(text: "User Issues: \(userIssues.count)", color: userIssues.isEmpty ? .green : .orange)
                        StatusBadge(text: "Project Issues: \(projectIssues.count)", color: projectIssues.isEmpty ? .green : .orange)
                        if staleProjects > 0 {
                            StatusBadge(text: "Missing Folders: \(staleProjects)", color: .red)
                        }
                        if dupCount > 0 {
                            StatusBadge(text: "Duplicate Skills: \(dupCount)", color: .orange)
                        }
                        Spacer()
                    }

                    ForEach(store.allDiagnostics.prefix(3)) { issue in
                        Button {
                            if let projPath = issue.projectPath {
                                store.openProject(projPath, tab: .assess)
                            } else {
                                store.openCleanup(subTab: .diagnostics)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: iconName(for: issue.severity))
                                    .foregroundStyle(color(for: issue.severity))
                                Text(issue.title)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                StatusBadge(text: issue.scopeLabel ?? "User", color: issue.projectPath == nil ? .blue : .orange)
                                Spacer()
                                Text(issue.projectPath != nil ? "Open Project Assess" : "Open Cleanup")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 4)
                    }

                    if totalIssues > 3 {
                        Text("+\(totalIssues - 3) more issue(s) available in Cleanup & Instructions or Projects.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.orange.opacity(0.25), lineWidth: 1)
                )
            }
        }
    }

    private var providerGridSection: some View {
        let installed = scan?.installedTools ?? []
        let grouped = Dictionary(grouping: installed, by: \.rule.provider)
        let providers = grouped.keys.sorted()

        return VStack(alignment: .leading, spacing: 12) {
            Text("Detected Providers & Tools")
                .font(.title3.weight(.semibold))

            if providers.isEmpty {
                Text("No AI tools detected in the current home directory.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 380), spacing: 14)], spacing: 14) {
                    ForEach(providers, id: \.self) { provider in
                        let tools = grouped[provider] ?? []
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                ToolIconView(
                                    toolId: "",
                                    provider: provider,
                                    fallbackSymbol: "square.grid.2x2",
                                    size: 18
                                )
                                Text(provider)
                                    .font(.headline)
                                Spacer()
                                Text("\(tools.count) tool\(tools.count == 1 ? "" : "s")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Divider()
                            ForEach(tools) { tool in
                                Button {
                                    store.openTool(tool.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        ToolIconView(
                                            toolId: tool.id,
                                            provider: tool.rule.provider,
                                            fallbackSymbol: tool.rule.symbolName,
                                            size: 22
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tool.rule.name)
                                                .font(.subheadline.weight(.medium))
                                            Text("\(tool.existingItemCount) active config item(s)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if tool.errorCount > 0 {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private func iconName(for severity: DiagnosticSeverity) -> String {
        switch severity {
        case .error: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func color(for severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .error: return .red
        case .warning: return .orange
        case .info: return .blue
        }
    }
}

private struct KPIItem: Identifiable {
    let id: String
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let action: () -> Void
}

private struct KPICard: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    let tint: Color
    var compactRow: Bool = false

    var body: some View {
        Group {
            if compactRow {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Text(value)
                        .font(.title3.bold().monospacedDigit())
                        .lineLimit(1)

                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: symbol)
                            .foregroundStyle(tint)
                    }
                    Text(value)
                        .font(.title2.bold())
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}
