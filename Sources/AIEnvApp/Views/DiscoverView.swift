import AIEnvCore
import AppKit
import SwiftUI

struct DiscoverView: View {
    @Bindable var store: AppStore

    @State private var category: TrendCategory = .mcpServers
    @State private var timeframe: TrendTimeframe = .month
    @State private var searchQuery: String = ""
    @State private var inspectedRepo: TrendingRepository?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentBody
        }
        .navigationTitle("Discover Hot AI Tools")
        .task {
            if store.trendingRepos.isEmpty && !store.isLoadingTrends {
                await store.loadTrendingRepositories(category: category, timeframe: timeframe, searchQuery: searchQuery)
            }
        }
        .sheet(item: $inspectedRepo) { repo in
            RepoDetailInstallSheet(store: store, repo: repo)
        }
    }

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("Category", selection: $category) {
                    ForEach(TrendCategory.allCases) { cat in
                        Text(cat.displayName).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 440)
                .onChange(of: category) { _, _ in reload() }

                Picker("Window", selection: $timeframe) {
                    ForEach(TrendTimeframe.allCases) { tf in
                        Text(tf.displayName).tag(tf)
                    }
                }
                .frame(width: 145)
                .onChange(of: timeframe) { _, _ in reload() }

                Spacer()

                Button {
                    reload(forceRefresh: true)
                } label: {
                    if store.isLoadingTrends {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh Trends", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(store.isLoadingTrends)
            }

            HStack(spacing: 10) {
                TextField("Search keywords or paste owner/repo or GitHub URL...", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { reload() }

                Button("Search / Lookup") {
                    reload()
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isLoadingTrends)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var contentBody: some View {
        if let err = store.trendErrorMessage {
            ContentUnavailableView(
                "Could Not Load GitHub Trends",
                systemImage: "wifi.exclamationmark",
                description: Text(err)
            )
        } else if store.isLoadingTrends && store.trendingRepos.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("Fetching trending AI repositories from GitHub...")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.trendingRepos.isEmpty {
            ContentUnavailableView(
                "No Repositories Found",
                systemImage: "flame",
                description: Text("Try a broader timeframe or search by keyword / owner/repo.")
            )
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                    ForEach(store.trendingRepos) { repo in
                        repoCard(repo)
                    }
                }
                .padding(20)
            }
        }
    }

    private func repoCard(_ repo: TrendingRepository) -> some View {
        let alreadyInstalled = isLikelyInstalled(repo)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(repo.fullName)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Label("\(repo.stars)", systemImage: "star.fill")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.orange)
                        Label("\(repo.forks)", systemImage: "tuningfork")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let lang = repo.language {
                            Text(lang)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if alreadyInstalled {
                            StatusBadge(text: "Installed", color: .green)
                        }
                    }
                }
                Spacer()
                if let url = URL(string: repo.htmlURL) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.plain)
                    .help("Open on GitHub")
                }
            }

            Text(repo.description.isEmpty ? "No description provided." : repo.description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if !repo.topics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(repo.topics.prefix(5), id: \.self) { topic in
                            Text(topic)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                if let lic = repo.licenseName {
                    Text(lic)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    inspectedRepo = repo
                } label: {
                    Label("Investigate & Install...", systemImage: "sparkles.rectangle.stack")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 175, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func reload(forceRefresh: Bool = false) {
        Task {
            await store.loadTrendingRepositories(
                category: category,
                timeframe: timeframe,
                searchQuery: searchQuery,
                forceRefresh: forceRefresh
            )
        }
    }

    private func isLikelyInstalled(_ repo: TrendingRepository) -> Bool {
        let lower = repo.name.lowercased()
        if (store.scanResult?.mcpServers ?? []).contains(where: { $0.name.lowercased() == lower || $0.args.contains(where: { $0.localizedCaseInsensitiveContains(repo.name) }) }) {
            return true
        }
        if store.centralizationReport.candidates.contains(where: { $0.assetName.lowercased() == lower }) {
            return true
        }
        return false
    }
}

private struct RepoDetailInstallSheet: View {
    @Bindable var store: AppStore
    let repo: TrendingRepository
    @Environment(\.dismiss) private var dismiss

    @State private var detail: RepoInspectionDetail?
    @State private var isLoadingDetail: Bool = true
    @State private var detailError: String?

    @State private var selectedCLIId: String = ""
    @State private var isInvestigatingAI: Bool = false
    @State private var aiResult: RepoAIInvestigation?
    @State private var aiError: String?

    @State private var mcpDraft: MCPServerDraft = MCPServerDraft(name: "")
    @State private var mcpArgsText: String = ""
    @State private var mcpEnvText: String = ""
    @State private var cliCommandText: String = ""
    @State private var selectedSkillToolIds: Set<String> = []
    @State private var selectedMCPToolIds: Set<String> = []

    @State private var isInstalling: Bool = false
    @State private var installSuccess: InstallExecutionResult?
    @State private var installError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            Divider()

            if isLoadingDetail {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting repository files & README...")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let detailError {
                ContentUnavailableView("Inspection Failed", systemImage: "exclamationmark.triangle", description: Text(detailError))
            } else if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let hint = detail.alreadyInstalledHint {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill").foregroundStyle(.blue)
                                Text(hint).font(.callout)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }

                        aiInvestigationSection(detail)
                        installActionSection(detail)
                        readmePreviewSection(detail)
                    }
                }
            }

            if let installSuccess {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(installSuccess.summary).font(.callout.weight(.medium))
                    }
                    if let out = installSuccess.commandOutput, !out.isEmpty {
                        Text(out)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(5)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if let installError {
                Text(installError).font(.caption).foregroundStyle(.red)
            }

            HStack {
                if let url = URL(string: repo.htmlURL) {
                    Button("Open GitHub Page") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth: 540, idealWidth: 760, maxWidth: 900, minHeight: 480, idealHeight: 640)
        .task {
            if selectedCLIId.isEmpty, let first = store.detectedCLIs.first {
                selectedCLIId = first.id
            }
            await loadDetail()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(repo.fullName).font(.title2.bold())
                    if let detail {
                        StatusBadge(text: detail.detectedInstall.label, color: .indigo)
                    }
                }
                Text(repo.description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Label("\(repo.stars) stars", systemImage: "star.fill").foregroundStyle(.orange)
                    Label("\(repo.forks) forks", systemImage: "tuningfork")
                    if let lang = repo.language { Text(lang) }
                    if let lic = repo.licenseName { Text(lic) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func aiInvestigationSection(_ detail: RepoInspectionDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI Pre-Install Investigation", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if !store.detectedCLIs.isEmpty {
                    Picker("CLI", selection: $selectedCLIId) {
                        ForEach(store.detectedCLIs) { cli in
                            Text(cli.name).tag(cli.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)

                    Button {
                        runAIInvestigation(detail)
                    } label: {
                        if isInvestigatingAI {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Investigating...")
                            }
                        } else {
                            Label("Investigate with AI", systemImage: "magnifyingglass")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInvestigatingAI || selectedCLIId.isEmpty)
                }
            }

            if store.detectedCLIs.isEmpty {
                Text("No installed AI CLI detected (claude, codex, agy, gemini, ollama).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let aiError {
                Text(aiError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.25)))
            } else if let aiResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        StatusBadge(
                            text: verdictLabel(aiResult.verdict),
                            color: verdictColor(aiResult.verdict)
                        )
                        Text(aiResult.summary)
                            .font(.callout.weight(.medium))
                            .textSelection(.enabled)
                    }

                    Text("Security & Trust: \(aiResult.securityAndTrust)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    Text("Environment Overlap: \(aiResult.overlapWithCurrentEnv)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    HStack(alignment: .top, spacing: 16) {
                        if !aiResult.pros.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Pros").font(.caption.weight(.semibold)).foregroundStyle(.green)
                                ForEach(aiResult.pros, id: \.self) { p in
                                    Text("• \(p)").font(.caption).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !aiResult.consAndRisks.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Risks & Caveats").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                                ForEach(aiResult.consAndRisks, id: \.self) { c in
                                    Text("• \(c)").font(.caption).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if let suggestedMCP = aiResult.suggestedMCPConfig {
                        Button("Apply AI-Suggested MCP Config to Form") {
                            let d = suggestedMCP.toDraft()
                            mcpDraft = d
                            mcpArgsText = d.args.joined(separator: " ")
                            mcpEnvText = d.env.keys.sorted().map { "\($0)=" }.joined(separator: "\n")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let suggestedCmd = aiResult.suggestedInstallCommand, !suggestedCmd.isEmpty {
                        let cmdWarnings = GitHubDiscoverService.detectDangerousCommandWarnings(in: suggestedCmd)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Use AI-Suggested Command: \(suggestedCmd)") {
                                cliCommandText = suggestedCmd
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if !cmdWarnings.isEmpty {
                                Label(
                                    "Caution: \(cmdWarnings.joined(separator: "; "))",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text("Run an AI security & overlap audit before installing this repository.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func installActionSection(_ detail: RepoInspectionDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("1-Click Install")
                .font(.headline)

            switch detail.detectedInstall {
            case let .agentSkill(skillPaths):
                let skillTools = store.centralizationReport.skillCapableTools.filter { $0.id != "shared-agents" }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Detected skill entries: \(skillPaths.joined(separator: ", "))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("Copies canonical skill into ~/.agents/skills and symlinks to selected tools:")
                        .font(.caption)

                    HStack(spacing: 12) {
                        ForEach(skillTools) { col in
                            Toggle(col.name, isOn: Binding(
                                get: { selectedSkillToolIds.contains(col.id) },
                                set: { if $0 { selectedSkillToolIds.insert(col.id) } else { selectedSkillToolIds.remove(col.id) } }
                            ))
                        }
                    }

                    Button {
                        installSkill()
                    } label: {
                        Label("1-Click Install Skill & Create Symlinks", systemImage: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstalling)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

            case .mcpServer:
                mcpInstallCard

            case .cliCommand:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Detected CLI Install Command:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("Command", text: $cliCommandText)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                        Button("Run Install Command") {
                            runCLIInstall()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isInstalling || cliCommandText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

            case .gitCloneOnly:
                VStack(alignment: .leading, spacing: 8) {
                    if !mcpDraft.command.isEmpty || !mcpDraft.url.isEmpty {
                        mcpInstallCard
                    }
                    HStack {
                        Text("Clone to workspace (~/Projects/\(repo.name))")
                            .font(.callout)
                        Spacer()
                        Button("Clone Repository") {
                            cloneRepo()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isInstalling)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var mcpInstallCard: some View {
        let writableTools = (store.scanResult?.installedTools ?? []).filter { $0.rule.mcpExtractors.contains(where: \.writable) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("Server Name", text: $mcpDraft.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                Picker("Transport", selection: $mcpDraft.transport) {
                    Text("stdio").tag("stdio")
                    Text("http").tag("http")
                }
                .frame(width: 120)
                if mcpDraft.transport == "stdio" {
                    TextField("Command", text: $mcpDraft.command)
                        .textFieldStyle(.roundedBorder)
                    TextField("Args", text: $mcpArgsText)
                        .textFieldStyle(.roundedBorder)
                } else {
                    TextField("URL", text: $mcpDraft.url)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if !mcpEnvText.isEmpty || !mcpDraft.env.isEmpty {
                Text("Environment Variables (KEY=VALUE per line — fill required tokens if any)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextEditor(text: $mcpEnvText)
                    .font(.caption.monospaced())
                    .frame(height: 55)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }

            HStack(spacing: 10) {
                Text("Register in:")
                    .font(.caption.weight(.medium))
                ForEach(writableTools) { tool in
                    Toggle(tool.rule.name, isOn: Binding(
                        get: { selectedMCPToolIds.contains(tool.id) },
                        set: { if $0 { selectedMCPToolIds.insert(tool.id) } else { selectedMCPToolIds.remove(tool.id) } }
                    ))
                }
            }

            Button {
                installMCP()
            } label: {
                Label("1-Click Register MCP Server", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isInstalling || selectedMCPToolIds.isEmpty || mcpDraft.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private func readmePreviewSection(_ detail: RepoInspectionDetail) -> some View {
        DisclosureGroup("README & Root Files (\(detail.rootFiles.count))") {
            VStack(alignment: .leading, spacing: 8) {
                if !detail.rootFiles.isEmpty {
                    Text("Files: \(detail.rootFiles.joined(separator: ", "))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(detail.readmeText.isEmpty ? "No README found." : String(detail.readmeText.prefix(8_000)))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(.top, 6)
        }
    }

    private func loadDetail() async {
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        do {
            let loaded = try await store.inspectTrendingRepository(repo)
            detail = loaded
            switch loaded.detectedInstall {
            case let .mcpServer(draft, _):
                mcpDraft = draft
                mcpArgsText = draft.args.joined(separator: " ")
                mcpEnvText = draft.env.keys.sorted().map { "\($0)=\(draft.env[$0] ?? "")" }.joined(separator: "\n")
            case let .cliCommand(cmd, _):
                cliCommandText = cmd
            default:
                break
            }
            selectedSkillToolIds = Set(store.centralizationReport.skillCapableTools.filter { $0.id != "shared-agents" }.map(\.id))
            let writable = (store.scanResult?.installedTools ?? []).filter { $0.rule.mcpExtractors.contains(where: \.writable) }
            selectedMCPToolIds = Set(writable.prefix(3).map(\.id))
        } catch {
            detailError = error.localizedDescription
        }
    }

    private func runAIInvestigation(_ detail: RepoInspectionDetail) {
        guard let assessor = store.detectedCLIs.first(where: { $0.id == selectedCLIId }) else { return }
        aiError = nil
        isInvestigatingAI = true
        Task {
            defer { isInvestigatingAI = false }
            do {
                aiResult = try await store.investigateRepositoryWithAI(detail: detail, assessor: assessor)
            } catch {
                aiError = error.localizedDescription
            }
        }
    }

    private func installSkill() {
        isInstalling = true
        installError = nil
        Task {
            defer { isInstalling = false }
            do {
                installSuccess = try await store.installSkillRepo(repo, targetToolIds: Array(selectedSkillToolIds))
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func installMCP() {
        isInstalling = true
        installError = nil
        var finalDraft = mcpDraft
        finalDraft.args = mcpArgsText.split(whereSeparator: \.isWhitespace).map(String.init)
        finalDraft.env = PathUtilities.parseKeyValueLines(mcpEnvText)

        Task {
            defer { isInstalling = false }
            do {
                installSuccess = try await store.installDiscoveredMCP(finalDraft, targetToolIds: Array(selectedMCPToolIds))
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func runCLIInstall() {
        isInstalling = true
        installError = nil
        Task {
            defer { isInstalling = false }
            do {
                installSuccess = try await store.runDiscoveredCLICommand(cliCommandText)
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func cloneRepo() {
        isInstalling = true
        installError = nil
        let targetDir = store.workspaceRoots.first.map {
            PathUtilities.expandTilde($0, homeDirectory: store.scanner.homeDirectory)
        } ?? store.scanner.homeDirectory.appendingPathComponent("Projects", isDirectory: true)
        Task {
            defer { isInstalling = false }
            do {
                installSuccess = try await store.cloneDiscoveredRepo(repo, into: targetDir)
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func verdictLabel(_ verdict: String) -> String {
        switch verdict.lowercased() {
        case "recommended": return "Recommended"
        case "caution": return "Caution"
        case "avoid": return "Avoid"
        case "already_covered": return "Already Covered"
        default: return verdict.capitalized
        }
    }

    private func verdictColor(_ verdict: String) -> Color {
        switch verdict.lowercased() {
        case "recommended": return .green
        case "caution": return .orange
        case "avoid": return .red
        case "already_covered": return .blue
        default: return .secondary
        }
    }
}
