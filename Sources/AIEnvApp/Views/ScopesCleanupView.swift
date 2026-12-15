import AIEnvCore
import AppKit
import SwiftUI

enum ScopesCleanupMode: String, CaseIterable, Identifiable {
    case diagnostics
    case centralize

    var id: String { rawValue }
}

private enum IssueKindFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case brokenMCP = "Broken MCP"
    case brokenSymlink = "Broken Symlinks"
    case staleProject = "Stale Projects"
    case conflicts = "Conflicts & Drift"
    case syntaxAndHooks = "Syntax & Hooks"

    var id: String { rawValue }
}

struct ScopesCleanupView: View {
    @Bindable var store: AppStore
    let mode: ScopesCleanupMode

    @State private var searchText: String = ""
    @State private var issueFilter: IssueKindFilter = .all
    @State private var statusFilter: AssetCentralizationStatus?

    @State private var repairingIssue: DiagnosticIssue?
    @State private var resolvingCandidate: CentralizationCandidate?
    @State private var showingBatchLinkSheet: Bool = false

    init(store: AppStore, mode: ScopesCleanupMode = .diagnostics) {
        self.store = store
        self.mode = mode
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(mode == .diagnostics ? "Global Diagnostics & Repair" : "Skill Centralization & Deduplication")
                    .font(.title3.weight(.semibold))
                Spacer()
                TextField("Filter...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch mode {
                case .diagnostics:
                    cleanupIssuesView
                case .centralize:
                    centralizeView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $repairingIssue) { issue in
            DiagnosticRepairSheet(store: store, issue: issue)
        }
        .sheet(item: $resolvingCandidate) { candidate in
            CentralizeResolveSheet(store: store, candidate: candidate)
        }
        .sheet(isPresented: $showingBatchLinkSheet) {
            BatchLinkSkillsSheet(store: store)
        }
    }

    // MARK: - Diagnostics & Issues

    private var cleanupIssuesView: some View {
        let issues = store.allDiagnostics
        let staleCount = store.projectScopeResult.staleProjects.count
        let brokenSymlinkCount = issues.filter { $0.kind == .brokenSymlink }.count

        let filtered = issues.filter { issue in
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                let q = searchText.trimmingCharacters(in: .whitespaces)
                let match = issue.title.localizedCaseInsensitiveContains(q)
                    || issue.detail.localizedCaseInsensitiveContains(q)
                    || issue.toolName.localizedCaseInsensitiveContains(q)
                    || (issue.path?.localizedCaseInsensitiveContains(q) ?? false)
                if !match { return false }
            }
            switch issueFilter {
            case .all: return true
            case .brokenMCP: return issue.kind == .brokenMCPCommand
            case .brokenSymlink: return issue.kind == .brokenSymlink
            case .staleProject: return issue.kind == .staleProjectEntry
            case .conflicts: return issue.kind == .scopeConflict || issue.kind == .mcpDrift
            case .syntaxAndHooks: return issue.kind == .parseError || issue.kind == .brokenHookCommand || issue.kind == .unreadable
            }
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Picker("Issue Type", selection: $issueFilter) {
                        ForEach(IssueKindFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    Spacer()

                    if staleCount > 0 {
                        Button {
                            Task {
                                do {
                                    try await store.cleanAllStaleProjectEntries()
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Clean Stale Projects (\(staleCount))", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }

                    if brokenSymlinkCount > 0 {
                        Button {
                            Task {
                                do {
                                    try await store.removeAllBrokenSymlinks()
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Remove Broken Symlinks (\(brokenSymlinkCount))", systemImage: "link.badge.plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if filtered.isEmpty {
                    ContentUnavailableView(
                        "Everything Looks Clean",
                        systemImage: "checkmark.shield.fill",
                        description: Text("No broken MCPs, dead symlinks, stale project references, or conflicts match your filter.")
                    )
                    .padding(.top, 30)
                } else {
                    VStack(spacing: 10) {
                        ForEach(filtered) { issue in
                            issueCleanupRow(issue)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func issueCleanupRow(_ issue: DiagnosticIssue) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : (issue.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                .font(.title3)
                .foregroundStyle(issue.severity == .error ? .red : (issue.severity == .warning ? .orange : .blue))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(issue.title)
                        .font(.headline)
                    StatusBadge(text: issue.scopeLabel ?? "User", color: issue.projectPath == nil ? .blue : .orange)
                    StatusBadge(text: issue.kind.displayName, color: .secondary)
                    ToolIconView(toolId: issue.toolId, provider: "", fallbackSymbol: "wrench", size: 16)
                    StatusBadge(text: issue.toolName, color: .indigo)
                }
                Text(issue.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let path = issue.path {
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if let projPath = issue.projectPath {
                    Button("Open Project") {
                        store.openProject(projPath, tab: .assess)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if issue.kind == .staleProjectEntry, let projPath = issue.projectPath {
                    Button("Remove Entry") {
                        Task {
                            do {
                                try await store.removeStaleProjectEntry(toolId: issue.toolId, projectPath: projPath)
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if issue.kind == .brokenSymlink, let path = issue.path {
                    Button("Delete Symlink") {
                        Task {
                            do {
                                let fix = DiagnosticFixOption(
                                    title: "Remove Broken Symlink",
                                    description: "",
                                    isDestructive: true,
                                    action: .removeBrokenSymlink(path: path)
                                )
                                _ = try await store.applyDiagnosticFix(fix)
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Analyze & Fix") {
                    repairingIssue = issue
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(issue.severity == .error ? Color.red.opacity(0.3) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Centralize & Deduplicate

    private var centralizeView: some View {
        let report = store.centralizationReport
        let filtered = report.candidates.filter { c in
            if let statusFilter, c.status != statusFilter { return false }
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                return c.assetName.localizedCaseInsensitiveContains(searchText)
            }
            return true
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    StatusBadge(text: "Identical Dupes: \(report.identicalDuplicateCount)", color: report.identicalDuplicateCount > 0 ? .orange : .green)
                    StatusBadge(text: "Diverged Dupes: \(report.divergedDuplicateCount)", color: report.divergedDuplicateCount > 0 ? .red : .secondary)
                    StatusBadge(text: "Local Only: \(report.singleLocalCount)", color: .teal)
                    StatusBadge(text: "Partial: \(report.partialCoverageCount)", color: .blue)
                    StatusBadge(text: "Centralized: \(report.centralizedCount)", color: .green)

                    Spacer()

                    if report.identicalDuplicateCount > 0 {
                        Button {
                            Task {
                                do {
                                    try await store.centralizeAllIdenticalDuplicates()
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Centralize All Identical (\(report.identicalDuplicateCount))", systemImage: "square.stack.3d.down.right")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        showingBatchLinkSheet = true
                    } label: {
                        Label("Link Hub Skills to Tools...", systemImage: "link.badge.plus")
                    }
                    .buttonStyle(.bordered)
                }

                Picker("Status", selection: $statusFilter) {
                    Text("All (\(report.candidates.count))").tag(AssetCentralizationStatus?.none)
                    Text("Identical Dupes").tag(AssetCentralizationStatus?.some(.identicalDuplicates))
                    Text("Diverged").tag(AssetCentralizationStatus?.some(.divergedDuplicates))
                    Text("Local Only").tag(AssetCentralizationStatus?.some(.singleLocalCopy))
                    Text("Partial Links").tag(AssetCentralizationStatus?.some(.partialSymlinkCoverage))
                    Text("Centralized").tag(AssetCentralizationStatus?.some(.centralized))
                }
                .pickerStyle(.segmented)

                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No Skills Found",
                        systemImage: "sparkles",
                        description: Text("No skills matched your current filter.")
                    )
                    .padding(.top, 24)
                } else {
                    VStack(spacing: 10) {
                        ForEach(filtered) { cand in
                            centralizationCandidateRow(cand)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func centralizationCandidateRow(_ cand: CentralizationCandidate) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(cand.assetName)
                        .font(.headline)
                    StatusBadge(text: cand.status.displayName, color: colorForCentralization(cand.status))
                }

                HStack(spacing: 6) {
                    ForEach(cand.locations) { loc in
                        let badgeColor: Color = {
                            if loc.toolId == "shared-agents" { return .indigo }
                            if loc.isBrokenSymlink { return .red }
                            if loc.isSymlink { return .blue }
                            return .teal
                        }()
                        let stateLabel = loc.toolId == "shared-agents"
                            ? "Hub"
                            : (loc.isBrokenSymlink ? "Broken" : (loc.isSymlink ? "Symlink" : "Local Copy"))
                        HStack(spacing: 4) {
                            ToolIconView(toolId: loc.toolId, provider: "", fallbackSymbol: "cpu", size: 14)
                            Text(loc.toolName)
                                .fontWeight(.medium)
                            Text("(\(stateLabel))")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(badgeColor.opacity(0.14), in: Capsule())
                    }
                }
            }

            Spacer()

            switch cand.status {
            case .identicalDuplicates, .hasBrokenLinks:
                Button {
                    let sourceId = cand.recommendedSourceToolId ?? cand.localCopyLocations.first?.toolId ?? "shared-agents"
                    let targets = cand.locations.filter { $0.toolId != "shared-agents" }.map(\.toolId)
                    Task {
                        do {
                            try await store.centralizeAsset(assetName: cand.assetName, sourceToolId: sourceId, targetToolIds: targets)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Centralize & Link", systemImage: "arrow.triangle.merge")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            case .divergedDuplicates:
                Button {
                    resolvingCandidate = cand
                } label: {
                    Label("Choose Canonical...", systemImage: "arrow.triangle.branch")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)

            case .singleLocalCopy, .partialSymlinkCoverage:
                Button {
                    resolvingCandidate = cand
                } label: {
                    Label("Share / Link Tools...", systemImage: "link")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .centralized:
                Label("Synced", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(cand.status == .divergedDuplicates ? Color.red.opacity(0.3) : (cand.status == .identicalDuplicates ? Color.orange.opacity(0.25) : Color.primary.opacity(0.08)), lineWidth: 1)
        )
    }

    private func colorForCentralization(_ status: AssetCentralizationStatus) -> Color {
        switch status {
        case .identicalDuplicates: return .orange
        case .divergedDuplicates, .hasBrokenLinks: return .red
        case .singleLocalCopy: return .teal
        case .partialSymlinkCoverage: return .blue
        case .centralized: return .green
        }
    }
}

private struct CentralizeResolveSheet: View {
    @Bindable var store: AppStore
    let candidate: CentralizationCandidate

    @Environment(\.dismiss) private var dismiss
    @State private var selectedSourceToolId: String = ""
    @State private var selectedTargets: Set<String> = []
    @State private var errorMsg: String?

    var body: some View {
        let sourceOptions = candidate.locations.filter { !$0.isBrokenSymlink }
        let capableTools = store.centralizationReport.skillCapableTools.filter { $0.id != "shared-agents" }

        VStack(alignment: .leading, spacing: 14) {
            Text("Centralize '\(candidate.assetName)'")
                .font(.title2.bold())
            Text("Moves the canonical copy to ~/.agents/skills/\(candidate.assetName) and replaces tool folders with symlinks. Any overwritten local copies are backed up first.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if sourceOptions.count > 1 {
                Text("1. Choose Canonical Source Copy")
                    .font(.headline)
                Picker("Canonical Copy", selection: $selectedSourceToolId) {
                    ForEach(sourceOptions) { loc in
                        let dateStr = loc.modifiedAt.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) } ?? "-"
                        Text("\(loc.toolName) (\(ByteCountFormatter.string(fromByteCount: loc.sizeBytes, countStyle: .file)), modified \(dateStr))")
                            .tag(loc.toolId)
                    }
                }
            }

            if let selectedLoc = sourceOptions.first(where: { $0.toolId == selectedSourceToolId }),
               let preview = loadSkillPreview(at: selectedLoc.entryURL) {
                Text("SKILL.md Preview (\(selectedLoc.toolName))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(preview)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 120)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }

            Text("2. Link These Tools via Symlink")
                .font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(capableTools) { col in
                    Toggle(isOn: Binding(
                        get: { selectedTargets.contains(col.id) },
                        set: { if $0 { selectedTargets.insert(col.id) } else { selectedTargets.remove(col.id) } }
                    )) {
                        Text(col.name)
                    }
                }
            }

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Centralize & Create Symlinks") {
                    Task {
                        do {
                            try await store.centralizeAsset(
                                assetName: candidate.assetName,
                                sourceToolId: selectedSourceToolId,
                                targetToolIds: Array(selectedTargets)
                            )
                            dismiss()
                        } catch {
                            errorMsg = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSourceToolId.isEmpty || selectedTargets.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 600, height: 500)
        .onAppear {
            selectedSourceToolId = candidate.recommendedSourceToolId
                ?? candidate.locations.first(where: { !$0.isBrokenSymlink })?.toolId
                ?? "shared-agents"
            let existingTargets = Set(candidate.locations.filter { $0.toolId != "shared-agents" }.map(\.toolId))
            if existingTargets.isEmpty {
                selectedTargets = Set(store.centralizationReport.skillCapableTools.filter { $0.id != "shared-agents" }.map(\.id))
            } else {
                selectedTargets = existingTargets
            }
        }
    }

    private func loadSkillPreview(at url: URL) -> String? {
        let skillMD = PathUtilities.isDirectory(at: url) ? url.appendingPathComponent("SKILL.md") : url
        guard let text = try? PathUtilities.safeReadString(at: skillMD, maxBytes: 128_000) else { return nil }
        return String(text.prefix(1_200))
    }
}

private struct BatchLinkSkillsSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTools: Set<String> = []
    @State private var errorMsg: String?

    var body: some View {
        let tools = store.centralizationReport.skillCapableTools.filter { $0.id != "shared-agents" }
        VStack(alignment: .leading, spacing: 14) {
            Text("Link ~/.agents/skills to Tools")
                .font(.title2.bold())
            Text("Creates symlinks from ~/.agents/skills/* into all selected tools where a skill is currently missing (never overwrites existing local copies).")
                .font(.callout)
                .foregroundStyle(.secondary)

            ForEach(tools) { col in
                Toggle(col.name, isOn: Binding(
                    get: { selectedTools.contains(col.id) },
                    set: { if $0 { selectedTools.insert(col.id) } else { selectedTools.remove(col.id) } }
                ))
            }

            if let errorMsg {
                Text(errorMsg).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Link Missing Skills") {
                    Task {
                        do {
                            try await store.linkAllHubSkills(to: Array(selectedTools))
                            dismiss()
                        } catch {
                            errorMsg = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedTools.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460, height: 340)
        .onAppear {
            selectedTools = Set(tools.map(\.id))
        }
    }
}
