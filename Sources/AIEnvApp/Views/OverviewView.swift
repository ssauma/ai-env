import AIEnvCore
import SwiftUI

struct OverviewView: View {
    @Bindable var store: AppStore
    @State private var repairingIssue: DiagnosticIssue?

    private var scan: ScanResult? { store.scanResult }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                kpiCardsSection
                diagnosticsSection
                providerGridSection
            }
            .padding(24)
        }
        .navigationTitle("Overview")
        .sheet(item: $repairingIssue) { issue in
            DiagnosticRepairSheet(store: store, issue: issue)
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI Environment")
                    .font(.largeTitle.bold())
                Text("Inspect fragmented settings, compare providers side-by-side, and manage safe snapshots.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                store.selectedSection = .compare
            } label: {
                Label("Compare Providers", systemImage: "rectangle.split.3x1")
            }
            .buttonStyle(.bordered)
        }
    }

    private var kpiCardsSection: some View {
        let detectedCount = scan?.installedTools.count ?? 0
        let totalRulesetCount = scan?.tools.count ?? 0
        let mcpCount = scan?.mcpServers.count ?? 0
        let mcpUniqueCount = Set(scan?.mcpServers.map(\.name) ?? []).count
        let assetCount = scan?.totalSkillAndRuleEntries ?? 0
        let issueCount = scan?.diagnostics.count ?? 0
        let latestSnap = store.snapshots.first

        return LazyVGrid(columns: [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ], spacing: 14) {
            KPICard(
                title: "Detected Tools",
                value: "\(detectedCount) / \(totalRulesetCount)",
                subtitle: "Active in ruleset",
                symbol: "cpu",
                tint: .blue
            )
            .onTapGesture { store.selectedSection = .tools }

            KPICard(
                title: "MCP Servers",
                value: "\(mcpUniqueCount)",
                subtitle: "\(mcpCount) registrations",
                symbol: "point.3.connected.trianglepath.dotted",
                tint: .purple
            )
            .onTapGesture { store.selectedSection = .compare }

            KPICard(
                title: "Skills & Rules",
                value: "\(assetCount)",
                subtitle: "Across local & ~/.agents",
                symbol: "doc.text.magnifyingglass",
                tint: .teal
            )
            .onTapGesture { store.selectedSection = .compare }

            KPICard(
                title: "Diagnostics",
                value: "\(issueCount)",
                subtitle: issueCount == 0 ? "All healthy" : "Items need attention",
                symbol: issueCount == 0 ? "checkmark.shield" : "exclamationmark.triangle",
                tint: issueCount == 0 ? .green : .orange
            )

            KPICard(
                title: "Backups",
                value: "\(store.snapshots.count)",
                subtitle: latestSnap.map { "Latest: \($0.manifest.label)" } ?? "No snapshots yet",
                symbol: "externaldrive",
                tint: .indigo
            )
            .onTapGesture { store.selectedSection = .backups }
        }
    }

    @ViewBuilder
    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Health & Drift Diagnostics")
                .font(.title3.weight(.semibold))

            if let diagnostics = scan?.diagnostics, !diagnostics.isEmpty {
                VStack(spacing: 8) {
                    ForEach(diagnostics) { issue in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: iconName(for: issue.severity))
                                .foregroundStyle(color(for: issue.severity))
                                .font(.title3)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(issue.title)
                                        .font(.headline)
                                    Text(issue.toolName)
                                        .font(.caption)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                }
                                Text(issue.detail)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                if let path = issue.path {
                                    Text(path)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                Button("Analyze & Fix") {
                                    repairingIssue = issue
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("Inspect") {
                                    if issue.toolName == "Cross-Provider MCP" {
                                        store.selectedSection = .compare
                                    } else {
                                        store.openTool(issue.toolId)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(color(for: issue.severity).opacity(0.25), lineWidth: 1)
                        )
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("No syntax errors, broken symlinks, or MCP drift detected.")
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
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
                            HStack {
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
                                        Image(systemName: tool.rule.symbolName)
                                            .frame(width: 20)
                                            .foregroundStyle(.blue)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tool.rule.name)
                                                .font(.subheadline.weight(.medium))
                                            Text("\(tool.existingItemCount) active config item(s)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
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

private struct KPICard: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    let tint: Color

    var body: some View {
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}
