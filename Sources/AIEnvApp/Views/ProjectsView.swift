import AIEnvCore
import AppKit
import SwiftUI

private enum ProjectListFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case issues = "Issues"
    case missing = "Missing"

    var id: String { rawValue }
}

private enum FindingSeverityFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case critical = "Critical"
    case warning = "Warning"
    case info = "Info"

    var id: String { rawValue }
}

struct ProjectsView: View {
    @Bindable var store: AppStore

    @State private var searchText: String = ""
    @State private var listFilter: ProjectListFilter = .all
    @State private var editingItem: ProjectConfigItem?
    @State private var inspectingItem: ProjectConfigItem?
    @State private var projectPendingRemoval: DiscoveredProject?
    @State private var showingCleanStaleConfirm: Bool = false

    private var filteredProjects: [DiscoveredProject] {
        store.projectScopeResult.projects.filter { project in
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                let match = project.name.localizedCaseInsensitiveContains(q)
                    || project.displayPath.localizedCaseInsensitiveContains(q)
                    || project.detectedToolIds.contains { $0.localizedCaseInsensitiveContains(q) }
                if !match { return false }
            }
            switch listFilter {
            case .all:
                return true
            case .issues:
                if let assessment = store.projectAssessments[project.path] {
                    return assessment.healthStatus == .critical || assessment.healthStatus == .needsAttention || project.hasConflictsOrErrors
                }
                return project.hasConflictsOrErrors
            case .missing:
                return !project.directoryExists
            }
        }
    }

    private var selectedProject: DiscoveredProject? {
        if let path = store.selectedProjectPath,
           let match = store.projectScopeResult.projects.first(where: { $0.path == path }) {
            return match
        }
        return filteredProjects.first ?? store.projectScopeResult.projects.first
    }

    var body: some View {
        HSplitView {
            masterPane
                .frame(minWidth: 275, idealWidth: 315, maxWidth: 390)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Projects")
        .sheet(item: $editingItem) { pItem in
            ConfigEditorSheet(store: store, item: pItem.toScannedItem())
        }
        .sheet(item: $inspectingItem) { pItem in
            ProjectItemInspectSheet(
                store: store,
                item: pItem,
                onEdit: {
                    inspectingItem = nil
                    editingItem = pItem
                }
            )
        }
        .confirmationDialog(
            "Remove Project from List?",
            isPresented: Binding(
                get: { projectPendingRemoval != nil },
                set: { if !$0 { projectPendingRemoval = nil } }
            ),
            presenting: projectPendingRemoval
        ) { project in
            Button("Remove '\(project.name)'", role: .destructive) {
                Task { await store.removeProjectFromList(project) }
                projectPendingRemoval = nil
            }
            Button("Cancel", role: .cancel) {
                projectPendingRemoval = nil
            }
        } message: { project in
            Text("Removes '\(project.displayPath)' from AIEnv's project list without deleting any files on disk.")
        }
        .confirmationDialog(
            "Clean Stale Project Entries?",
            isPresented: $showingCleanStaleConfirm
        ) {
            Button("Clean Stale References", role: .destructive) {
                Task {
                    do {
                        try await store.cleanAllStaleProjectEntries()
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes missing-directory project references from ~/.claude.json and ~/.codex/config.toml (pre-edit backups are created automatically).")
        }
    }

    // MARK: - Master Pane

    private var masterPane: some View {
        let staleCount = store.projectScopeResult.staleProjects.count

        return VStack(spacing: 10) {
            VStack(spacing: 8) {
                HStack {
                    Text("Projects (\(store.projectScopeResult.projects.count))")
                        .font(.headline)
                    Spacer()
                    if staleCount > 0 {
                        Button("Clean Stale (\(staleCount))") {
                            showingCleanStaleConfirm = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.orange)
                    }
                    Button {
                        pickProjectFolder()
                    } label: {
                        Label("Add Project", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                TextField("Search projects, paths, or tools...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Filter", selection: $listFilter) {
                    ForEach(ProjectListFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding([.horizontal, .top], 12)

            if filteredProjects.isEmpty {
                ContentUnavailableView(
                    "No Matching Projects",
                    systemImage: "folder.badge.questionmark",
                    description: Text(store.projectScopeResult.projects.isEmpty
                        ? "Click Add Project to inspect any repository's AI harness."
                        : "No projects match the current search or filter.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredProjects, selection: $store.selectedProjectPath) { project in
                    projectRow(project)
                        .tag(project.path)
                }
                .listStyle(.inset)
            }
        }
    }

    private func projectRow(_ project: DiscoveredProject) -> some View {
        let health = effectiveHealth(for: project)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(healthColor(health, directoryExists: project.directoryExists))
                    .frame(width: 8, height: 8)
                Text(project.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(project.items.count) items")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(project.displayPath)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 4) {
                ForEach(project.registrationSources, id: \.self) { src in
                    Text(src.shortBadge)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(src == .manual ? Color.indigo.opacity(0.16) : Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(src == .manual ? .indigo : .secondary)
                }

                if !project.directoryExists {
                    Text("Missing")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.16), in: Capsule())
                        .foregroundStyle(.red)
                } else {
                    ForEach(project.detectedToolIds.prefix(3), id: \.self) { toolId in
                        HStack(spacing: 3) {
                            ToolIconView(toolId: toolId, provider: "", fallbackSymbol: "cpu", size: 12)
                            Text(shortToolLabel(toolId))
                        }
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                    }
                    if project.detectedToolIds.count > 3 {
                        Text("+\(project.detectedToolIds.count - 3)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let project = selectedProject {
            VStack(spacing: 0) {
                detailHeader(project)
                Divider()
                HStack {
                    Picker("Project Workspace", selection: $store.selectedProjectTab) {
                        ForEach(ProjectsTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 440)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.bar)

                Divider()

                Group {
                    switch store.selectedProjectTab {
                    case .structure:
                        ProjectStructureTabView(
                            store: store,
                            project: project,
                            onEditItem: { editingItem = $0 },
                            onInspectItem: { inspectingItem = $0 },
                            onRemoveProject: { projectPendingRemoval = project }
                        )
                    case .assess:
                        ProjectAssessTabView(
                            store: store,
                            project: project,
                            onEditItem: { editingItem = $0 }
                        )
                    case .improve:
                        ProjectImproveTabView(
                            store: store,
                            project: project
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: "\(project.path)-\(project.items.count)") {
                await store.prepareProjectMetadata(for: project)
            }
        } else {
            ContentUnavailableView {
                Label("Select a Project", systemImage: "folder.badge.gearshape")
            } description: {
                Text("Select a discovered project on the left or add any local repository folder to inspect, assess, and improve its AI harness.")
            } actions: {
                Button("Add Project...") {
                    pickProjectFolder()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func detailHeader(_ project: DiscoveredProject) -> some View {
        let health = effectiveHealth(for: project)
        let profile = store.goalProfile(for: project)

        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(project.name)
                        .font(.title2.bold())
                    StatusBadge(
                        text: project.directoryExists ? health.displayName : "Missing on Disk",
                        color: healthColor(health, directoryExists: project.directoryExists)
                    )
                    if let assessed = store.projectAssessments[project.path] {
                        StatusBadge(text: "Score \(assessed.overallScore)/100", color: scoreColor(assessed.overallScore))
                    }
                }

                HStack(spacing: 8) {
                    Text(project.displayPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    ForEach(project.registrationSources, id: \.self) { src in
                        StatusBadge(text: src.shortBadge, color: src == .manual ? .indigo : .secondary)
                    }
                }

                if !profile.primaryStacks.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(profile.primaryStacks, id: \.self) { stack in
                            Text(stack)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.12), in: Capsule())
                                .foregroundStyle(.purple)
                        }
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if project.directoryExists {
                    Button {
                        store.revealInFinder(URL(fileURLWithPath: project.path))
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .help("Reveal in Finder")
                }

                Button("Remove from List", role: .destructive) {
                    projectPendingRemoval = project
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task { await store.refreshAll(detectChanges: true) }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isActivityInProgress)

                Button {
                    store.selectedProjectTab = .assess
                    Task { await store.assessProject(project) }
                } label: {
                    Label("Assess", systemImage: "checkmark.shield")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.selectedProjectTab = .improve
                    Task {
                        let gp = await store.resolveGoalProfile(for: project)
                        await store.generateImprovementPlan(for: project, goalProfile: gp)
                    }
                } label: {
                    Label("Improve", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func pickProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.registerProject(at: url) }
        }
    }

    private func effectiveHealth(for project: DiscoveredProject) -> HarnessHealthStatus {
        if let assessed = store.projectAssessments[project.path] {
            return assessed.healthStatus
        }
        if !project.directoryExists { return .critical }
        if project.isHarnessEmpty { return .empty }
        if project.hasConflictsOrErrors { return .needsAttention }
        return .healthy
    }

    private func healthColor(_ status: HarnessHealthStatus, directoryExists: Bool) -> Color {
        if !directoryExists { return .red }
        switch status {
        case .healthy: return .green
        case .needsAttention: return .orange
        case .critical: return .red
        case .empty: return .secondary
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 85 { return .green }
        if score >= 50 { return .orange }
        return .red
    }

    private func shortToolLabel(_ toolId: String) -> String {
        switch toolId {
        case "claude-code": return "Claude"
        case "codex": return "Codex"
        case "gemini-cli": return "Gemini"
        case "cursor": return "Cursor"
        case "windsurf": return "Windsurf"
        case "github-copilot": return "Copilot"
        case "vscode-mcp": return "VS Code"
        case "kiro": return "Kiro"
        case "roo-code": return "Roo"
        case "cline": return "Cline"
        case "aider": return "Aider"
        case "opencode": return "OpenCode"
        case "continue": return "Continue"
        case "amp": return "Amp"
        case "zed-ai": return "Zed"
        case "shared-agents": return "Shared"
        default: return toolId
        }
    }
}

// MARK: - R2: Harness Structure Tab

private struct ProjectStructureTabView: View {
    @Bindable var store: AppStore
    let project: DiscoveredProject
    let onEditItem: (ProjectConfigItem) -> Void
    let onInspectItem: (ProjectConfigItem) -> Void
    let onRemoveProject: () -> Void

    private var brokenItems: [ProjectConfigItem] {
        project.items.filter { $0.componentStatus.isError }
    }

    private var estimatedInstructionTokens: Int {
        store.cachedInstructionTokenCounts[project.path] ?? 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !project.directoryExists {
                    missingDirectoryCard
                } else {
                    summaryStrip
                    if !brokenItems.isEmpty || !project.diagnostics.isEmpty {
                        brokenAndMalformedCard
                    }
                    if project.isHarnessEmpty {
                        emptyHarnessCard
                    } else {
                        instructionsSection
                        mcpServersSection
                        skillsAndPromptsSection
                        hooksAndSettingsSection
                    }
                    inheritedBaselineSection
                }
            }
            .padding(20)
        }
    }

    private var missingDirectoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.title2)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Project Directory Not Found on Disk")
                        .font(.headline)
                    Text("'\(project.displayPath)' does not exist. You can remove it from AIEnv's project list or clean stale Claude/Codex project references.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button("Remove from List", role: .destructive) {
                    onRemoveProject()
                }
                .buttonStyle(.bordered)

                ForEach(project.registrationSources.filter { $0.toolId != nil }, id: \.self) { src in
                    if let toolId = src.toolId {
                        Button("Remove Stale Entry from \(src.shortBadge)") {
                            Task {
                                do {
                                    try await store.removeStaleProjectEntry(toolId: toolId, projectPath: project.path)
                                } catch {
                                    store.errorMessage = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.3)))
    }

    private var summaryStrip: some View {
        let skillTotal = project.skillAndPromptItems.reduce(0) { $0 + ($1.format == .directory ? max(1, $1.childCount) : 1) }

        return LazyVGrid(columns: [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ], spacing: 12) {
            HarnessTile(
                title: "Detected Tools",
                value: "\(project.detectedToolIds.count)",
                subtitle: project.detectedToolIds.isEmpty ? "None" : project.detectedToolIds.prefix(3).joined(separator: ", "),
                symbol: "cpu",
                tint: .blue
            )
            HarnessTile(
                title: "Instructions & Tokens",
                value: "\(project.instructionItems.count)",
                subtitle: "~\(estimatedInstructionTokens) est. tokens",
                symbol: "doc.text",
                tint: .indigo
            )
            HarnessTile(
                title: "MCP Servers",
                value: "\(project.mcpServers.count)",
                subtitle: "\(project.mcpServers.filter { !$0.disabled }.count) active",
                symbol: "point.3.connected.trianglepath.dotted",
                tint: .purple
            )
            HarnessTile(
                title: "Skills / Commands",
                value: "\(skillTotal)",
                subtitle: "\(project.skillAndPromptItems.count) container(s)",
                symbol: "sparkles",
                tint: .teal
            )
            HarnessTile(
                title: "Hooks & Settings",
                value: "\(project.hookAndSettingsItems.count)",
                subtitle: "\(project.overridesUserSettings.count) scope override(s)",
                symbol: "slider.horizontal.3",
                tint: project.overridesUserSettings.contains(where: \.isConflict) ? .orange : .green
            )
        }
    }

    private var brokenAndMalformedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text("Broken / Malformed Items (\(brokenItems.count + project.diagnostics.count))")
                    .font(.headline)
                    .foregroundStyle(.red)
                Spacer()
                Button("Open Assess & Auto-Fix") {
                    store.selectedProjectTab = .assess
                    Task { await store.assessProject(project) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            }

            ForEach(brokenItems) { item in
                HStack(alignment: .top, spacing: 10) {
                    StatusBadge(text: statusShortLabel(item.componentStatus), color: .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(item.relativePath) (\(item.toolName))")
                            .font(.subheadline.monospaced().weight(.medium))
                        Text(SecretRedactor.redactInlineSecrets(item.componentStatus.displayLabel))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    if item.format != .directory && !item.symlinkInfo.isBroken {
                        Button("Edit") { onEditItem(item) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Button("Finder") { store.revealInFinder(item.resolvedURL) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }

            ForEach(project.diagnostics) { diag in
                HStack(alignment: .top, spacing: 10) {
                    StatusBadge(text: diag.kind.displayName, color: diag.severity == .error ? .red : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SecretRedactor.redactInlineSecrets(diag.title))
                            .font(.subheadline.weight(.medium))
                        Text(SecretRedactor.redactInlineSecrets(diag.detail))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.3)))
    }

    private var emptyHarnessCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.badge.plus")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No Project-Level Harness Configured")
                        .font(.headline)
                    Text("This repository currently inherits your global user baseline. Generate a goal-aligned CLAUDE.md / AGENTS.md harness in the Improve tab.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Create Goal-Aligned Harness") {
                    store.selectedProjectTab = .improve
                    Task {
                        let gp = await store.resolveGoalProfile(for: project)
                        await store.generateImprovementPlan(for: project, goalProfile: gp)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var instructionsSection: some View {
        componentSection(
            title: "Instruction & Rule Files",
            items: project.instructionItems,
            emptyMessage: "No project instruction or rule files (CLAUDE.md, AGENTS.md, .cursor/rules, etc.)."
        )
    }

    private var mcpServersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("MCP Servers (\(project.mcpServers.count))")
                .font(.title3.weight(.semibold))

            if project.mcpServers.isEmpty {
                Text("No project-scoped MCP servers configured.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(spacing: 8) {
                    ForEach(project.mcpServers) { mcp in
                        let hasConflict = project.overridesUserSettings.contains { $0.category == "MCP Server" && $0.keyName == mcp.name && $0.isConflict }
                        let hasBrokenDiag = project.diagnostics.contains { $0.kind == .brokenMCPCommand && $0.mcpServerName == mcp.name }

                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    ToolIconView(toolId: mcp.toolId, provider: "", fallbackSymbol: "server.rack", size: 18)
                                    Text(mcp.name)
                                        .font(.headline)
                                    StatusBadge(text: mcp.toolName, color: .blue)
                                    StatusBadge(text: mcp.disabled ? "Disabled" : mcp.transport.uppercased(), color: mcp.disabled ? .secondary : .purple)
                                    if hasBrokenDiag {
                                        StatusBadge(text: "Broken", color: .red)
                                    } else if hasConflict {
                                        StatusBadge(text: "Overrides User", color: .orange)
                                    }
                                }
                                Text(SecretRedactor.redactInlineSecrets(mcpTargetSummary(mcp)))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                if !mcp.env.isEmpty {
                                    Text("Env keys: \(mcp.env.keys.sorted().joined(separator: ", "))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                                Text(mcp.sourcePath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(hasBrokenDiag ? Color.red.opacity(0.35) : (hasConflict ? Color.orange.opacity(0.3) : Color.primary.opacity(0.08)))
                        )
                    }
                }
            }
        }
    }

    private var skillsAndPromptsSection: some View {
        componentSection(
            title: "Skills, Prompts, Commands & Agents",
            items: project.skillAndPromptItems,
            emptyMessage: "No project-scoped skills, prompts, commands, or agents directories."
        )
    }

    private var hooksAndSettingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            componentSection(
                title: "Hooks, MCP Configs & Tool Settings",
                items: project.hookAndSettingsItems,
                emptyMessage: "No project-scoped hook or tool settings files."
            )

            if !project.overridesUserSettings.isEmpty {
                Text("Scope Overrides (Project vs User Baseline)")
                    .font(.headline)
                    .padding(.top, 4)

                VStack(spacing: 6) {
                    ForEach(project.overridesUserSettings) { ov in
                        HStack(spacing: 10) {
                            StatusBadge(
                                text: ov.isConflict ? "Conflict" : (ov.userValue == nil ? "Project Only" : "Matches User"),
                                color: ov.isConflict ? .orange : (ov.userValue == nil ? .blue : .green)
                            )
                            ToolIconView(toolId: ov.toolId, provider: "", fallbackSymbol: "slider.horizontal.3", size: 16)
                            Text("\(ov.toolName) • \(ov.keyName)")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Text("User: \(ov.userValue.map { SecretRedactor.redactInlineSecrets($0) } ?? "—")")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text("Project: \(SecretRedactor.redactInlineSecrets(ov.projectValue))")
                                .font(.caption.monospaced())
                                .fontWeight(.medium)
                                .foregroundStyle(ov.isConflict ? .orange : .primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ov.isConflict ? Color.orange.opacity(0.08) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var inheritedBaselineSection: some View {
        let base = project.inheritedBaseline
        return VStack(alignment: .leading, spacing: 10) {
            Text("Inherited Global Baseline (User Level)")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 10) {
                baselineRow(title: "Global Tools", values: base.inheritedGlobalTools, tint: .blue)
                baselineRow(title: "Global MCPs", values: base.inheritedGlobalMCPNames, tint: .purple)
                baselineRow(title: "Global Skills", values: base.inheritedGlobalSkillNames, tint: .teal)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
        }
    }

    private func baselineRow(title: String, values: [String], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) (\(values.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if values.isEmpty {
                Text("None")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(values.prefix(25), id: \.self) { val in
                            StatusBadge(text: val, color: tint)
                        }
                        if values.count > 25 {
                            Text("+\(values.count - 25) more")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func componentSection(title: String, items: [ProjectConfigItem], emptyMessage: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(title) (\(items.count))")
                .font(.title3.weight(.semibold))

            if items.isEmpty {
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        projectConfigItemRow(item)
                    }
                }
            }
        }
    }

    private func projectConfigItemRow(_ item: ProjectConfigItem) -> some View {
        let status = item.componentStatus
        let statusColor: Color = status.isError ? .red : (item.symlinkInfo.isSymlink ? .blue : .green)

        return HStack(alignment: .center, spacing: 12) {
            ToolIconView(
                toolId: item.toolId,
                provider: "",
                fallbackSymbol: item.format == .directory ? "folder.fill" : "doc.text",
                size: 20
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.relativePath)
                        .font(.subheadline.monospaced().weight(.medium))
                    StatusBadge(text: item.toolName, color: .indigo)
                    StatusBadge(text: statusShortLabel(status), color: statusColor)
                    if item.allowJSONC && item.format == .json {
                        StatusBadge(text: "JSONC", color: .secondary)
                    }
                }

                HStack(spacing: 10) {
                    if item.format == .directory {
                        Text("\(item.childCount) item(s)")
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                        if item.kind == .rules && !status.isError,
                           let text = try? PathUtilities.safeReadString(at: item.resolvedURL, maxBytes: 512_000) {
                            Text("• ~\(InstructionAnalyzer.estimateTokenCount(for: text)) tokens")
                        }
                    }
                    if let target = item.symlinkInfo.target {
                        Text("• → \(target)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if let err = item.parseError, !err.isEmpty {
                    Text(SecretRedactor.redactInlineSecrets(err))
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button("Inspect") {
                    onInspectItem(item)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if item.format != .directory && !item.symlinkInfo.isBroken {
                    Button("Edit") {
                        onEditItem(item)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button {
                    store.revealInFinder(item.resolvedURL)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reveal in Finder")
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(status.isError ? Color.red.opacity(0.3) : Color.primary.opacity(0.08))
        )
    }

    private func statusShortLabel(_ status: ProjectHarnessComponentStatus) -> String {
        switch status {
        case .valid: return "Valid"
        case .symlink: return "Symlink"
        case .brokenSymlink: return "Broken Symlink"
        case .malformed: return "Malformed"
        case .unreadable: return "Unreadable"
        }
    }

    private func mcpTargetSummary(_ mcp: MCPServerEntry) -> String {
        if let cmd = mcp.command {
            return ([cmd] + mcp.args).joined(separator: " ")
        }
        return mcp.url ?? mcp.transport
    }
}

private struct HarnessTile: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: symbol)
                    .foregroundStyle(tint)
            }
            Text(value)
                .font(.title3.bold().monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
    }
}

private struct ProjectItemInspectSheet: View {
    @Bindable var store: AppStore
    let item: ProjectConfigItem
    let onEdit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.relativePath)
                        .font(.title2.bold().monospaced())
                    Text("\(item.toolName) • \(item.kind.displayName) • \(item.resolvedURL.path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                StatusBadge(
                    text: item.componentStatus.isError ? "Error" : (item.symlinkInfo.isSymlink ? "Symlink" : "Valid"),
                    color: item.componentStatus.isError ? .red : (item.symlinkInfo.isSymlink ? .blue : .green)
                )
            }

            if let err = item.parseError {
                Text(SecretRedactor.redactInlineSecrets(err))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if item.format == .directory {
                let children = (try? FileManager.default.contentsOfDirectory(atPath: item.resolvedURL.path))?.filter { $0 != ".DS_Store" }.sorted() ?? []
                if children.isEmpty {
                    ContentUnavailableView("Empty Directory", systemImage: "folder")
                } else {
                    List(children, id: \.self) { name in
                        let childURL = item.resolvedURL.appendingPathComponent(name)
                        let sym = PathUtilities.inspectSymlink(at: childURL)
                        HStack {
                            Image(systemName: PathUtilities.isDirectory(at: childURL) ? "folder.fill" : "doc.text")
                                .foregroundStyle(sym.isBroken ? .red : .secondary)
                            Text(name).font(.callout.monospaced())
                            if let target = sym.target {
                                Text("→ \(target)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(sym.isBroken ? .red : .blue)
                            }
                            Spacer()
                        }
                    }
                    .listStyle(.inset)
                }
            } else {
                let rawText = (try? PathUtilities.safeReadString(at: item.resolvedURL)) ?? "(Unable to read file)"
                let redacted = SecretRedactor.redactInlineSecrets(rawText)
                ScrollView {
                    Text(redacted)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
            }

            HStack {
                Button("Reveal in Finder") {
                    store.revealInFinder(item.resolvedURL)
                }
                .buttonStyle(.bordered)
                Spacer()
                if item.format != .directory && !item.symlinkInfo.isBroken {
                    Button("Open in Editor") {
                        onEdit()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 740, height: 540)
    }
}

// MARK: - R3: Assess Tab

private struct ProjectAssessTabView: View {
    @Bindable var store: AppStore
    let project: DiscoveredProject
    let onEditItem: (ProjectConfigItem) -> Void

    @State private var severityFilter: FindingSeverityFilter = .all
    @State private var selectedCLIId: String = ""
    @State private var aiNotes: String = ""

    private var assessment: ProjectHarnessAssessment? {
        store.projectAssessments[project.path]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                controlBar
                if let assessment {
                    scoreOverviewCard(assessment)
                    categoryScoresGrid(assessment)
                    findingsSection(assessment)
                    if let aiRun = assessment.aiSupplement {
                        aiSupplementSection(aiRun)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Ready to Assess \(project.name)", systemImage: "checkmark.shield")
                    } description: {
                        Text("Run deterministic checks across integrity, secret hygiene, MCP/hooks, instructions, tool coverage, and goal alignment.")
                    } actions: {
                        Button("Run Assessment") {
                            Task { await store.assessProject(project) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 30)
                }
            }
            .padding(20)
        }
        .task(id: project.path) {
            if selectedCLIId.isEmpty, let first = store.detectedCLIs.first {
                selectedCLIId = first.id
            }
            if store.projectAssessments[project.path] == nil {
                await store.assessProject(project)
            }
        }
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await store.assessProject(project) }
            } label: {
                if store.isAssessingProject {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Assessing...")
                    }
                } else {
                    Label("Run Assessment", systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isAssessingProject)

            Spacer()

            if !store.detectedCLIs.isEmpty {
                TextField("Optional AI focus note...", text: $aiNotes)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)

                Picker("CLI", selection: $selectedCLIId) {
                    ForEach(store.detectedCLIs) { cli in
                        Text(cli.name).tag(cli.id)
                    }
                }
                .labelsHidden()
                .frame(width: 155)

                Button {
                    guard let cli = store.detectedCLIs.first(where: { $0.id == selectedCLIId }) else { return }
                    Task {
                        do {
                            _ = try await store.runProjectAIDeepAudit(for: project, assessor: cli, customNotes: aiNotes)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("AI Deep Audit", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .disabled(store.isAssessingProject || selectedCLIId.isEmpty)
            }
        }
    }

    private func scoreOverviewCard(_ assessment: ProjectHarnessAssessment) -> some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(spacing: 2) {
                Text("\(assessment.overallScore)")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(scoreColor(assessment.overallScore))
                Text("/ 100")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 78, height: 78)
            .background(scoreColor(assessment.overallScore).opacity(0.14), in: RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    StatusBadge(text: assessment.healthStatus.displayName, color: healthColor(assessment.healthStatus))
                    StatusBadge(text: "Critical: \(assessment.criticalCount)", color: assessment.criticalCount > 0 ? .red : .secondary)
                    StatusBadge(text: "Warning: \(assessment.warningCount)", color: assessment.warningCount > 0 ? .orange : .secondary)
                    StatusBadge(text: "Info: \(assessment.infoCount)", color: .blue)
                }
                Text(assessment.summary)
                    .font(.body)
                Text("Assessed \(assessment.assessedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private func categoryScoresGrid(_ assessment: ProjectHarnessAssessment) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 12)], spacing: 12) {
            ForEach(assessment.categoryScores) { cat in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(cat.category.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text("\(Int((cat.weight * 100).rounded()))%")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        StatusBadge(text: "\(cat.score)/100", color: scoreColor(cat.score))
                    }
                    Text(cat.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
            }
        }
    }

    private func findingsSection(_ assessment: ProjectHarnessAssessment) -> some View {
        let filtered = assessment.findings.filter { finding in
            switch severityFilter {
            case .all: return true
            case .critical: return finding.severity == .critical
            case .warning: return finding.severity == .warning
            case .info: return finding.severity == .info
            }
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Findings (\(filtered.count))")
                    .font(.title3.weight(.semibold))
                Spacer()
                Picker("Severity", selection: $severityFilter) {
                    ForEach(FindingSeverityFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
            }

            if filtered.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("No findings match the current severity filter.")
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(spacing: 10) {
                    ForEach(filtered) { finding in
                        findingRow(finding)
                    }
                }
            }
        }
    }

    private func findingRow(_ finding: HarnessFinding) -> some View {
        let sevColor: Color = finding.severity == .critical ? .red : (finding.severity == .warning ? .orange : .blue)
        let matchingItem = finding.targetRelativePath.flatMap { rel in
            project.items.first(where: { $0.relativePath == rel })
        }

        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: finding.severity == .critical ? "xmark.octagon.fill" : (finding.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                .font(.title3)
                .foregroundStyle(sevColor)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    StatusBadge(text: finding.severity.displayName, color: sevColor)
                    StatusBadge(text: finding.category.displayName, color: .secondary)
                    Text(finding.title)
                        .font(.headline)
                }
                Text(finding.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let rel = finding.targetRelativePath {
                    Text(rel)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Text("Remediation: \(finding.remediation)")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                if let autoFix = finding.autoFixKind {
                    Button(autoFixLabel(autoFix)) {
                        Task {
                            do {
                                try await store.applyProjectAutoFix(autoFix, project: project)
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(autoFixTint(autoFix))
                    .controlSize(.small)
                }

                if let matchingItem, matchingItem.format != .directory && !matchingItem.symlinkInfo.isBroken {
                    Button("Edit File") {
                        onEditItem(matchingItem)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(sevColor.opacity(0.25)))
    }

    private func aiSupplementSection(_ run: AssessmentRun) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI Deep Audit Supplement (\(run.assessorName))", systemImage: "sparkles")
                    .font(.title3.weight(.semibold))
                Spacer()
                if let score = run.report.overallScore {
                    StatusBadge(text: "AI Score: \(score)/100", color: scoreColor(score))
                }
                Text(String(format: "%.1fs", run.durationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(run.report.summary)
                .font(.body)
                .textSelection(.enabled)

            if !run.report.findings.isEmpty {
                ForEach(run.report.findings) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            StatusBadge(text: f.severity.rawValue.uppercased(), color: f.severity == .high ? .red : .orange)
                            Text(f.title).font(.subheadline.weight(.semibold))
                        }
                        Text(f.detail).font(.caption).foregroundStyle(.secondary)
                        if !f.recommendation.isEmpty {
                            Text("Recommendation: \(f.recommendation)").font(.caption)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if let raw = run.report.rawMarkdownFallback, !raw.isEmpty {
                Text(raw)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.blue.opacity(0.22)))
    }

    private func autoFixLabel(_ kind: HarnessAutoFixKind) -> String {
        switch kind {
        case .removeBrokenSymlink: return "Remove Symlink"
        case .convertJSONCToStrictJSON: return "Convert to Strict JSON"
        case .removeStaleProjectEntry: return "Remove Stale Entry"
        case .openGoalImprovement: return "Fix in Improve"
        }
    }

    private func autoFixTint(_ kind: HarnessAutoFixKind) -> Color {
        switch kind {
        case .removeBrokenSymlink, .removeStaleProjectEntry: return .red
        case .convertJSONCToStrictJSON, .openGoalImprovement: return .accentColor
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 85 { return .green }
        if score >= 50 { return .orange }
        return .red
    }

    private func healthColor(_ status: HarnessHealthStatus) -> Color {
        switch status {
        case .healthy: return .green
        case .needsAttention: return .orange
        case .critical: return .red
        case .empty: return .secondary
        }
    }
}

// MARK: - R4: Improve Tab

private struct ProjectImproveTabView: View {
    @Bindable var store: AppStore
    let project: DiscoveredProject

    @State private var preset: ProjectGoalPreset = .autoDetected
    @State private var summary: String = ""
    @State private var stacksText: String = ""
    @State private var commandsText: String = ""
    @State private var goalsText: String = ""
    @State private var constraintsText: String = ""
    @State private var targetTools: Set<String> = ["claude-code", "codex"]
    @State private var preferSharedInstructions: Bool = true

    @State private var selectedActionIds: Set<String> = []
    @State private var expandedActionIds: Set<String> = []
    @State private var selectedCLIId: String = ""
    @State private var aiRefineNotes: String = ""
    @State private var lastApplyResult: HarnessApplyResult?
    @State private var batchPendingRollback: HarnessRollbackBatch?
    @State private var planValidationErrors: [String] = []
    @State private var isValidatingPlan: Bool = false

    private let selectableTools: [(id: String, name: String)] = [
        ("claude-code", "Claude Code"),
        ("codex", "Codex"),
        ("gemini-cli", "Gemini CLI"),
        ("cursor", "Cursor"),
        ("github-copilot", "GitHub Copilot"),
        ("windsurf", "Windsurf"),
        ("aider", "Aider")
    ]

    private var currentPlan: HarnessImprovementPlan? {
        store.projectPlans[project.path]
    }

    private var rollbackBatches: [HarnessRollbackBatch] {
        store.projectRollbackBatches[project.path] ?? []
    }

    private var validationTaskKey: String {
        guard let plan = currentPlan else { return "none" }
        let selectedKey = selectedActionIds.sorted().joined(separator: ",")
        return "\(plan.projectPath)-\(plan.generatedAt.timeIntervalSince1970)-\(selectedKey)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                goalProfileCard
                planControlsBar
                if let lastApplyResult {
                    applySuccessBanner(lastApplyResult)
                }
                if let plan = currentPlan {
                    planReviewSection(plan)
                }
                rollbackSection
            }
            .padding(20)
        }
        .task(id: project.path) {
            lastApplyResult = nil
            let resolvedProfile = await store.resolveGoalProfile(for: project)
            loadProfileIntoEditor(resolvedProfile)
            store.loadRollbackBatches(for: project.path)
            if selectedCLIId.isEmpty, let first = store.detectedCLIs.first {
                selectedCLIId = first.id
            }
            syncSelectionFromPlan()
        }
        .task(id: validationTaskKey) {
            guard let plan = currentPlan, !selectedActionIds.isEmpty else {
                planValidationErrors = []
                isValidatingPlan = false
                return
            }
            isValidatingPlan = true
            let errors = await store.validateImprovementPlanAsync(plan, selectedActionIds: selectedActionIds)
            if !Task.isCancelled {
                planValidationErrors = errors
                isValidatingPlan = false
            }
        }
        .onChange(of: currentPlan?.generatedAt) { _, _ in
            syncSelectionFromPlan()
        }
        .onChange(of: currentPlan?.actions.map(\.id) ?? []) { _, _ in
            syncSelectionFromPlan()
        }
        .confirmationDialog(
            "Rollback Applied Harness Changes?",
            isPresented: Binding(
                get: { batchPendingRollback != nil },
                set: { if !$0 { batchPendingRollback = nil } }
            ),
            presenting: batchPendingRollback
        ) { batch in
            Button("Restore Batch '\(batch.id)'", role: .destructive) {
                Task {
                    do {
                        _ = try await store.rollbackProjectBatch(batch)
                        lastApplyResult = nil
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
                batchPendingRollback = nil
            }
            Button("Cancel", role: .cancel) {
                batchPendingRollback = nil
            }
        } message: { batch in
            Text("Restores \(batch.entries.count) file(s) in '\(batch.projectName)' back to their exact pre-apply state.")
        }
    }

    private var goalProfileCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Project Goal Profile")
                        .font(.title3.weight(.semibold))
                    Text("Auto-inferred from manifests and README; customize goals, verification commands, and target tools before generating improvements.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Re-Infer from Repo") {
                    Task {
                        let inferred = await store.inferGoalProfile(for: project)
                        loadProfileIntoEditor(inferred)
                        store.showToast("Re-inferred goals from repository manifests")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Save Goal Profile") {
                    let profile = buildGoalProfile()
                    Task {
                        do {
                            try await store.saveGoalProfile(profile)
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                Picker("Preset", selection: $preset) {
                    ForEach(ProjectGoalPreset.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .frame(width: 240)
                .onChange(of: preset) { _, newPreset in
                    applyPresetDefaultsIfNeeded(newPreset)
                }

                TextField("Primary Stacks (comma-separated, e.g. Swift, macOS)", text: $stacksText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Project Goal Summary")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Describe what this project does and what matters most...", text: $summary)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Verification Commands (one per line)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $commandsText)
                        .font(.caption.monospaced())
                        .frame(height: 82)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Priority Goals (one per line)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $goalsText)
                        .font(.caption)
                        .frame(height: 82)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Constraints & Safety Rules (one per line)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $constraintsText)
                        .font(.caption)
                        .frame(height: 82)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                }
            }

            HStack(spacing: 14) {
                Text("Target Tools:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(selectableTools, id: \.id) { tool in
                    Toggle(isOn: Binding(
                        get: { targetTools.contains(tool.id) },
                        set: { isOn in
                            if isOn { targetTools.insert(tool.id) } else { targetTools.remove(tool.id) }
                        }
                    )) {
                        HStack(spacing: 5) {
                            ToolIconView(toolId: tool.id, provider: "", fallbackSymbol: "cpu", size: 14)
                            Text(tool.name)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }
                Spacer()
                Toggle("Prefer Shared Instructions (AGENTS.md)", isOn: $preferSharedInstructions)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var planControlsBar: some View {
        HStack(spacing: 12) {
            Button {
                let profile = buildGoalProfile()
                Task {
                    do {
                        try await store.saveGoalProfile(profile)
                        let plan = await store.generateImprovementPlan(for: project, goalProfile: profile)
                        selectedActionIds = Set(plan.actions.map(\.id))
                        expandedActionIds = Set(plan.actions.prefix(2).map(\.id))
                        lastApplyResult = nil
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
            } label: {
                if store.isImprovingProject {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Generating Plan...")
                    }
                } else {
                    Label("Generate Improvement Plan", systemImage: "wand.and.stars")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isImprovingProject || !project.directoryExists)

            Spacer()

            if !store.detectedCLIs.isEmpty, let plan = currentPlan {
                TextField("Optional AI refinement note...", text: $aiRefineNotes)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 210)

                Picker("CLI", selection: $selectedCLIId) {
                    ForEach(store.detectedCLIs) { cli in
                        Text(cli.name).tag(cli.id)
                    }
                }
                .labelsHidden()
                .frame(width: 145)

                Button {
                    guard let cli = store.detectedCLIs.first(where: { $0.id == selectedCLIId }) else { return }
                    let profile = buildGoalProfile()
                    Task {
                        do {
                            let updated = try await store.refineImprovementPlanWithAI(
                                for: project,
                                goalProfile: profile,
                                currentPlan: plan,
                                assessor: cli,
                                customNotes: aiRefineNotes
                            )
                            selectedActionIds = Set(updated.actions.map(\.id))
                            expandedActionIds = Set(updated.actions.map(\.id))
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Refine with AI CLI", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .disabled(store.isImprovingProject || selectedCLIId.isEmpty)
            }
        }
    }

    private func applySuccessBanner(_ result: HarnessApplyResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.summary)
                    .font(.callout.weight(.medium))
                Text("Modified: \(result.appliedRelativePaths.joined(separator: ", "))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.3)))
    }

    private func planReviewSection(_ plan: HarnessImprovementPlan) -> some View {
        let validationErrors = selectedActionIds.isEmpty ? [] : planValidationErrors

        return VStack(alignment: .leading, spacing: 14) {
            if !plan.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(plan.notes, id: \.self) { note in
                        Text("• \(note)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            if plan.actions.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("No deterministic improvements needed — this project's harness already matches its goal profile.")
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                HStack(spacing: 12) {
                    Text("Proposed Changes (\(selectedActionIds.count)/\(plan.actions.count) selected)")
                        .font(.title3.weight(.semibold))

                    Button("Select All") {
                        selectedActionIds = Set(plan.actions.map(\.id))
                    }
                    .buttonStyle(.link)

                    Button("Clear") {
                        selectedActionIds.removeAll()
                    }
                    .buttonStyle(.link)

                    Spacer()

                    if !selectedActionIds.isEmpty {
                        if isValidatingPlan {
                            StatusBadge(text: "Validating...", color: .secondary)
                        } else if validationErrors.isEmpty {
                            StatusBadge(text: "Validation Passed", color: .green)
                        } else {
                            StatusBadge(text: "\(validationErrors.count) Validation Error(s)", color: .red)
                        }
                    }

                    Button {
                        Task {
                            do {
                                let res = try await store.applyImprovementPlan(plan, selectedActionIds: selectedActionIds)
                                lastApplyResult = res
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("Apply Selected (\(selectedActionIds.count))", systemImage: "checkmark.shield.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedActionIds.isEmpty || isValidatingPlan || !validationErrors.isEmpty || store.isBusy)
                }

                if !validationErrors.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(validationErrors, id: \.self) { err in
                            Text("• \(err)")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                ForEach(plan.actions) { action in
                    actionCard(action)
                }
            }
        }
    }

    private func actionCard(_ action: HarnessImprovementAction) -> some View {
        let isSelected = selectedActionIds.contains(action.id)
        let isExpanded = expandedActionIds.contains(action.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { isSelected },
                    set: { on in
                        if on { selectedActionIds.insert(action.id) } else { selectedActionIds.remove(action.id) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(action.title)
                            .font(.headline)
                        StatusBadge(text: operationLabel(action.operation), color: operationColor(action.operation))
                        StatusBadge(text: action.category.displayName, color: .secondary)
                        StatusBadge(
                            text: action.validationResult.isValid ? "Valid Syntax" : (action.validationResult.message ?? "Invalid"),
                            color: action.validationResult.isValid ? .green : .red
                        )
                    }
                    Text(action.targetRelativePath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(action.rationale)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Text("+\(action.diff.addedCount) / -\(action.diff.removedCount)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)

                    Button(isExpanded ? "Hide Diff" : "Preview Diff") {
                        if isExpanded {
                            expandedActionIds.remove(action.id)
                        } else {
                            expandedActionIds.insert(action.id)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if isExpanded {
                DiffLinesView(diff: action.diff)
                    .frame(height: min(260, max(120, CGFloat(action.diff.lines.count) * 18 + 20)))
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(action.validationResult.isValid ? Color.primary.opacity(0.08) : Color.red.opacity(0.4))
        )
    }

    private var rollbackSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Rollback History (\(rollbackBatches.count))")
                    .font(.title3.weight(.semibold))
                Spacer()
                if let latest = rollbackBatches.first {
                    Button {
                        batchPendingRollback = latest
                    } label: {
                        Label("Undo Last Apply (Rollback)", systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .disabled(store.isBusy)
                }
            }

            if rollbackBatches.isEmpty {
                Text("Applying improvements automatically saves a rollback batch here so you can undo changes anytime.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(rollbackBatches) { batch in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(batch.id)
                                    .font(.subheadline.monospaced().weight(.medium))
                                Text("\(batch.createdAt.formatted(date: .abbreviated, time: .shortened)) • \(batch.entries.count) file(s): \(batch.entries.map(\.relativePath).joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Restore") {
                                batchPendingRollback = batch
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isBusy)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func syncSelectionFromPlan() {
        if let plan = currentPlan {
            selectedActionIds = Set(plan.actions.map(\.id))
            expandedActionIds = Set(plan.actions.prefix(2).map(\.id))
        } else {
            selectedActionIds = []
            expandedActionIds = []
        }
    }

    private func loadProfileIntoEditor(_ profile: ProjectGoalProfile) {
        preset = profile.preset
        summary = profile.summary
        stacksText = profile.primaryStacks.joined(separator: ", ")
        commandsText = profile.verificationCommands.joined(separator: "\n")
        goalsText = profile.priorityGoals.joined(separator: "\n")
        constraintsText = profile.constraints.joined(separator: "\n")
        targetTools = Set(profile.targetTools.isEmpty ? ["claude-code", "codex"] : profile.targetTools)
        preferSharedInstructions = profile.preferSharedInstructions
    }

    private func buildGoalProfile() -> ProjectGoalProfile {
        let stacks = stacksText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let commands = commandsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let goals = goalsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let constraints = constraintsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return ProjectGoalProfile(
            projectPath: project.path,
            preset: preset,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            primaryStacks: stacks,
            verificationCommands: commands,
            priorityGoals: goals,
            constraints: constraints,
            targetTools: targetTools.isEmpty ? ["claude-code", "codex"] : targetTools.sorted(),
            preferSharedInstructions: preferSharedInstructions
        )
    }

    private func applyPresetDefaultsIfNeeded(_ newPreset: ProjectGoalPreset) {
        switch newPreset {
        case .strictSecurity:
            let secRule = "Never hardcode secrets; enforce approval_policy = on-request and workspace-write sandbox."
            if !constraintsText.contains(secRule) {
                constraintsText = constraintsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? secRule
                    : constraintsText + "\n" + secRule
            }
        case .macOSSwiftApp:
            if commandsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commandsText = "swift build\nswift test"
            }
        case .typeScriptWeb:
            if commandsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commandsText = "npm run typecheck\nnpm test"
            }
        default:
            break
        }
    }

    private func operationLabel(_ op: HarnessImprovementOperation) -> String {
        switch op {
        case .createFile: return "Create"
        case .updateFile: return "Update"
        case .appendLines: return "Append"
        case .removeBrokenSymlink: return "Remove Symlink"
        }
    }

    private func operationColor(_ op: HarnessImprovementOperation) -> Color {
        switch op {
        case .createFile: return .green
        case .updateFile: return .blue
        case .appendLines: return .teal
        case .removeBrokenSymlink: return .red
        }
    }
}
