import AIEnvCore
import SwiftUI

struct AssessView: View {
    @Bindable var store: AppStore

    @State private var selectedCLIIds: Set<String> = []
    @State private var focus: AssessmentFocus = .fullSystem
    @State private var customNotes: String = ""
    @State private var selectedRunId: String?
    @State private var previewProposal: InstructionOptimizationProposal?

    private var selectedRun: AssessmentRun? {
        if let selectedRunId, let match = store.assessmentRuns.first(where: { $0.id == selectedRunId }) {
            return match
        }
        return store.assessmentRuns.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerSection
                if !store.recentChanges.isEmpty {
                    recentChangesBannerCard
                }
                instructionInventoryCard
                cliAssessorControlCard
                assessmentResultsSection
            }
            .padding(24)
        }
        .navigationTitle("Assess")
        .onAppear {
            if selectedCLIIds.isEmpty, let first = store.detectedCLIs.first {
                selectedCLIIds = [first.id]
            }
        }
        .onChange(of: store.detectedCLIs) { _, newValue in
            if selectedCLIIds.isEmpty, let first = newValue.first {
                selectedCLIIds = [first.id]
            }
        }
        .sheet(item: $previewProposal) { proposal in
            OptimizationDiffSheet(store: store, proposal: proposal)
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("System Assessment & Instruction Optimizer")
                .font(.largeTitle.bold())
            Text("Use installed AI CLIs (read-only) to audit security, MCP drift, and optimize CLAUDE.md / AGENTS.md / GEMINI.md.")
                .foregroundStyle(.secondary)
        }
    }

    private var recentChangesBannerCard: some View {
        let actionable = store.recentChanges.filter { $0.changeType != .removed }
        let itemsToAssess = actionable.isEmpty ? store.recentChanges : actionable

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.badge.clock.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Newly Added / Changed Configuration Items (\(store.recentChanges.count))")
                        .font(.headline)
                    Text("Run a targeted AI CLI audit on these detected changes to inspect security, conflicts, and redundancies.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Dismiss") {
                    store.dismissRecentChanges()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task {
                        await store.assessDetectedChanges(itemsToAssess, assessorIds: selectedCLIIds)
                    }
                } label: {
                    if store.isAssessing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Assessing...")
                        }
                    } else {
                        Label("Assess Added/Changed Items", systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.detectedCLIs.isEmpty || store.isAssessing)
            }

            VStack(spacing: 6) {
                ForEach(store.recentChanges.prefix(6)) { change in
                    HStack(spacing: 8) {
                        StatusBadge(
                            text: change.changeType.displayName,
                            color: change.changeType == .added ? .green : (change.changeType == .modified ? .orange : .red)
                        )
                        StatusBadge(text: change.category.displayName, color: .secondary)
                        Text(change.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("(\(change.toolName) • \(change.scopeLabel))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let path = change.path {
                            Text(path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private var instructionInventoryCard: some View {
        let inventory = store.instructionInventory
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Global Instruction Files Inventory")
                        .font(.title3.weight(.semibold))
                    Text("\(inventory.documents.count) file(s) • ~\(inventory.totalEstimatedTokens) estimated context tokens")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !inventory.sharedHeadingOverlap.isEmpty {
                    StatusBadge(
                        text: "\(inventory.sharedHeadingOverlap.count) overlapping heading(s)",
                        color: .orange
                    )
                }
            }

            if inventory.documents.isEmpty {
                Text("No global instruction files (CLAUDE.md, AGENTS.md, GEMINI.md, rules/*) detected.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12)], spacing: 12) {
                    ForEach(inventory.documents) { doc in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                ToolIconView(toolId: doc.toolId, provider: "", fallbackSymbol: "doc.text", size: 18)
                                Text(doc.toolName)
                                    .font(.headline)
                                Spacer()
                                StatusBadge(text: "~\(doc.estimatedTokens) tok", color: .blue)
                            }
                            Text(doc.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 10) {
                                Text("\(doc.lineCount) lines")
                                Text("•")
                                Text(ByteCountFormatter.string(fromByteCount: Int64(doc.byteCount), countStyle: .file))
                                Text("•")
                                Text("\(doc.headings.count) headings")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var cliAssessorControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run Assessment with Installed AI CLIs")
                        .font(.title3.weight(.semibold))
                    Text("Secrets and auth files are stripped before sending. Select multiple CLIs to cross-check in parallel.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task {
                        let runs = await store.runAssessments(
                            assessorIds: selectedCLIIds,
                            focus: focus,
                            customNotes: customNotes
                        )
                        if let first = runs.first {
                            selectedRunId = first.id
                        }
                    }
                } label: {
                    if store.isAssessing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Assessing...")
                        }
                    } else {
                        Label("Run Assessment (\(selectedCLIIds.count))", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCLIIds.isEmpty || store.isAssessing)
            }

            if store.detectedCLIs.isEmpty {
                Text("No supported AI CLIs (claude, codex, agy, gemini, ollama) were found in PATH or standard directories.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 360), spacing: 10)], spacing: 10) {
                    ForEach(store.detectedCLIs) { cli in
                        Toggle(isOn: Binding(
                            get: { selectedCLIIds.contains(cli.id) },
                            set: { isOn in
                                if isOn { selectedCLIIds.insert(cli.id) } else { selectedCLIIds.remove(cli.id) }
                            }
                        )) {
                            HStack(spacing: 8) {
                                ToolIconView(toolId: cli.id, provider: cli.provider, fallbackSymbol: "terminal", size: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cli.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(cli.provider) • \(cli.version)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            HStack(spacing: 14) {
                Picker("Focus", selection: $focus) {
                    ForEach(AssessmentFocus.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .frame(maxWidth: 420)

                TextField("Optional focus notes (e.g. 'Keep concise, merge duplicate rules')", text: $customNotes)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    @ViewBuilder
    private var assessmentResultsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Assessment Reports (\(store.assessmentRuns.count))")
                    .font(.title3.weight(.semibold))
                Spacer()
                if !store.assessmentRuns.isEmpty {
                    Picker("Report", selection: Binding<String?>(
                        get: { selectedRun?.id },
                        set: { selectedRunId = $0 }
                    )) {
                        ForEach(store.assessmentRuns) { run in
                            let scoreText = run.report.overallScore.map { " [\($0)/100]" } ?? ""
                            Text("\(run.assessorName)\(scoreText) • \(run.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .tag(String?.some(run.id))
                        }
                    }
                    .frame(maxWidth: 440)

                    if let run = selectedRun {
                        Button(role: .destructive) {
                            store.deleteAssessmentRun(run)
                            selectedRunId = store.assessmentRuns.first?.id
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete selected assessment run")
                    }
                }
            }

            if let run = selectedRun {
                reportDetailView(run)
            } else {
                ContentUnavailableView(
                    "No Assessment Reports Yet",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("Select one or more installed AI CLIs above and click Run Assessment to analyze your setup and instruction files.")
                )
                .frame(minHeight: 220)
            }
        }
    }

    private func reportDetailView(_ run: AssessmentRun) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Summary header
            HStack(alignment: .top, spacing: 16) {
                if let score = run.report.overallScore {
                    VStack(spacing: 2) {
                        Text("\(score)")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(scoreColor(score))
                        Text("/ 100")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 72, height: 72)
                    .background(scoreColor(score).opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(run.assessorName)
                            .font(.headline)
                        StatusBadge(text: run.focus.rawValue, color: .blue)
                        Text(String(format: "%.1fs", run.durationSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let err = run.errorMessage {
                        Text(err)
                            .font(.callout)
                            .foregroundStyle(.red)
                    } else {
                        Text(run.report.summary)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))

            // Category Scores
            if !run.report.categories.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                    ForEach(run.report.categories) { cat in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(cat.name)
                                    .font(.subheadline.weight(.semibold))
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
                    }
                }
            }

            // Instruction Optimizations (CLAUDE.md / AGENTS.md / GEMINI.md)
            if !run.report.instructionOptimizations.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Instruction Optimization Proposals (\(run.report.instructionOptimizations.count))")
                        .font(.headline)

                    ForEach(run.report.instructionOptimizations) { prop in
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(prop.path)
                                        .font(.subheadline.monospaced().weight(.semibold))
                                    if let delta = prop.estimatedTokenDelta {
                                        let label = delta <= 0 ? "\(delta) tokens" : "+\(delta) tokens"
                                        StatusBadge(text: label, color: delta <= 0 ? .green : .orange)
                                    }
                                }
                                Text(prop.rationale)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Preview Diff & Apply...") {
                                previewProposal = prop
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue.opacity(0.25)))
                    }
                }
            }

            // Findings
            if !run.report.findings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Findings (\(run.report.findings.count))")
                        .font(.headline)
                    ForEach(run.report.findings) { finding in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                StatusBadge(text: finding.severity.rawValue.uppercased(), color: severityColor(finding.severity))
                                Text(finding.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(finding.category)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(finding.detail)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            if !finding.recommendation.isEmpty {
                                Text("Recommendation: \(finding.recommendation)")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                            if !finding.affectedPaths.isEmpty {
                                Text(finding.affectedPaths.joined(separator: ", "))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }

            // Action Plan
            if !run.report.actionPlan.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Prioritized Action Plan")
                        .font(.headline)
                    ForEach(run.report.actionPlan.sorted { $0.priority < $1.priority }) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Text("#\(item.priority)")
                                .font(.caption.monospaced().weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.15), in: Capsule())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                if !item.detail.isEmpty {
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            // Raw fallback if CLI returned prose instead of JSON
            if let raw = run.report.rawMarkdownFallback, !raw.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Raw CLI Output")
                        .font(.headline)
                    Text(raw)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 80 { return .green }
        if score >= 60 { return .orange }
        return .red
    }

    private func severityColor(_ severity: AssessmentSeverity) -> Color {
        switch severity {
        case .high: return .red
        case .medium: return .orange
        case .low: return .blue
        case .info: return .secondary
        }
    }
}

private struct OptimizationDiffSheet: View {
    @Bindable var store: AppStore
    let proposal: InstructionOptimizationProposal
    @Environment(\.dismiss) private var dismiss

    @State private var currentText: String = ""
    @State private var editedOptimized: String = ""
    @State private var errorMsg: String?

    var body: some View {
        let diff = LineDiffEngine.diff(original: currentText, modified: editedOptimized)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Optimize Instruction File")
                        .font(.title2.bold())
                    Text(proposal.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("+\(diff.addedCount) / -\(diff.removedCount) lines")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(proposal.rationale)
                .font(.callout)
                .foregroundStyle(.secondary)

            DiffLinesView(diff: diff)

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Label("Creates a pre-edit backup before writing atomically.", systemImage: "shield.checkered")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply Optimization") {
                    Task {
                        do {
                            let finalProposal = InstructionOptimizationProposal(
                                id: proposal.id,
                                toolId: proposal.toolId,
                                itemId: proposal.itemId,
                                path: proposal.path,
                                rationale: proposal.rationale,
                                estimatedTokenDelta: proposal.estimatedTokenDelta,
                                optimizedContent: editedOptimized
                            )
                            try await store.applyInstructionOptimization(finalProposal)
                            dismiss()
                        } catch {
                            errorMsg = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!diff.hasChanges)
            }
        }
        .padding(20)
        .frame(minWidth: 540, idealWidth: 780, maxWidth: 920, minHeight: 480, idealHeight: 620)
        .onAppear {
            currentText = store.loadCurrentInstructionText(for: proposal)
            editedOptimized = proposal.optimizedContent.hasSuffix("\n")
                ? proposal.optimizedContent
                : proposal.optimizedContent + "\n"
        }
    }
}
