import AIEnvCore
import SwiftUI

struct DiagnosticRepairSheet: View {
    @Bindable var store: AppStore
    let issue: DiagnosticIssue

    @Environment(\.dismiss) private var dismiss

    @State private var analysis: DiagnosticAnalysis?
    @State private var previewingFix: DiagnosticFixOption?
    @State private var fixResultMessage: String?
    @State private var errorMsg: String?

    @State private var selectedCLIId: String = ""
    @State private var isRunningAI: Bool = false
    @State private var aiResponse: AIDiagnosticResponse?
    @State private var showingAIDiff: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let analysis {
                        rootCauseSection(analysis)
                        if let snippet = analysis.codeSnippet {
                            snippetSection(snippet)
                        }
                        proposedFixesSection(analysis)
                    }
                    aiDeepAnalysisSection
                }
            }

            if let fixResultMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(fixResultMessage)
                        .font(.callout)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth: 540, idealWidth: 760, maxWidth: 900, minHeight: 480, idealHeight: 620)
        .onAppear {
            analysis = store.analyzeDiagnostic(issue)
            if selectedCLIId.isEmpty, let first = store.detectedCLIs.first {
                selectedCLIId = first.id
            }
        }
        .sheet(item: $previewingFix) { fix in
            if let orig = fix.previewOriginal, let mod = fix.previewModified {
                FixDiffPreviewSheet(
                    title: fix.title,
                    description: fix.description,
                    original: orig,
                    modified: mod,
                    onApply: {
                        applyFix(fix)
                    }
                )
            }
        }
        .sheet(isPresented: $showingAIDiff) {
            if let proposed = aiResponse?.proposedFileContent {
                let current = loadCurrentFileText()
                FixDiffPreviewSheet(
                    title: "Apply AI-Proposed Fix",
                    description: aiResponse?.rootCause ?? issue.title,
                    original: current,
                    modified: proposed,
                    onApply: {
                        applyAIFix(proposed)
                    }
                )
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : (issue.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                .font(.title)
                .foregroundStyle(issue.severity == .error ? .red : (issue.severity == .warning ? .orange : .blue))

            VStack(alignment: .leading, spacing: 4) {
                Text(issue.title)
                    .font(.title2.bold())
                HStack(spacing: 8) {
                    ToolIconView(toolId: issue.toolId, provider: "", fallbackSymbol: "wrench", size: 18)
                    StatusBadge(text: issue.toolName, color: .blue)
                    StatusBadge(text: issue.kind.rawValue, color: .secondary)
                    if let path = issue.path {
                        Text(path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
        }
    }

    private func rootCauseSection(_ analysis: DiagnosticAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Root-Cause Analysis")
                .font(.headline)
            Text(analysis.rootCauseSummary)
                .font(.body)
                .textSelection(.enabled)

            if !analysis.evidenceLines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(analysis.evidenceLines, id: \.self) { line in
                        Text("• \(line)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func snippetSection(_ snippet: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Surrounding Lines")
                .font(.headline)
            Text(snippet)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
        }
    }

    private func proposedFixesSection(_ analysis: DiagnosticAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Auto-Fix Options")
                .font(.headline)

            if analysis.proposedFixes.isEmpty {
                Text("No automatic one-click fix applies directly. Use AI Deep Analysis below or inspect the file in Tools.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(analysis.proposedFixes) { fix in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fix.title)
                                .font(.subheadline.weight(.semibold))
                            Text(fix.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if fix.previewOriginal != nil && fix.previewModified != nil {
                            Button("Preview Diff & Fix...") {
                                previewingFix = fix
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Button(fix.isDestructive ? "Remove" : "Apply Fix") {
                                applyFix(fix)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(fix.isDestructive ? .red : .accentColor)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var aiDeepAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Deep Analysis with Installed AI CLI")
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
                        runAI()
                    } label: {
                        if isRunningAI {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Analyzing...")
                            }
                        } else {
                            Label("Analyze with AI", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isRunningAI || selectedCLIId.isEmpty)
                }
            }

            if store.detectedCLIs.isEmpty {
                Text("No installed AI CLI detected (claude, codex, agy, gemini, ollama).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let aiResponse {
                VStack(alignment: .leading, spacing: 8) {
                    Text(aiResponse.rootCause)
                        .font(.subheadline.weight(.semibold))
                    if !aiResponse.explanation.isEmpty {
                        Text(aiResponse.explanation)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if !aiResponse.steps.isEmpty {
                        ForEach(Array(aiResponse.steps.enumerated()), id: \.offset) { idx, step in
                            Text("\(idx + 1). \(step)")
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                    if aiResponse.proposedFileContent != nil {
                        Button("Preview AI File Fix & Apply...") {
                            showingAIDiff = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func applyFix(_ fix: DiagnosticFixOption) {
        errorMsg = nil
        Task {
            do {
                let msg = try await store.applyDiagnosticFix(fix)
                fixResultMessage = msg
                analysis = store.analyzeDiagnostic(issue)
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func applyAIFix(_ content: String) {
        errorMsg = nil
        Task {
            do {
                try await store.applyAIFixedFileContent(issue: issue, newContent: content)
                fixResultMessage = "Applied AI-proposed fix to \(issue.path ?? issue.toolName)"
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func runAI() {
        guard let analysis,
              let assessor = store.detectedCLIs.first(where: { $0.id == selectedCLIId }) else {
            return
        }
        errorMsg = nil
        isRunningAI = true
        Task {
            defer { isRunningAI = false }
            do {
                aiResponse = try await store.runAIDiagnosticAnalysis(
                    issue: issue,
                    analysis: analysis,
                    assessor: assessor
                )
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func loadCurrentFileText() -> String {
        guard let path = issue.path else { return "" }
        let url = PathUtilities.expandTilde(path, homeDirectory: store.scanner.homeDirectory)
        return (try? PathUtilities.safeReadString(at: url)) ?? ""
    }
}

private struct FixDiffPreviewSheet: View {
    let title: String
    let description: String
    let original: String
    let modified: String
    let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let diff = LineDiffEngine.diff(original: original, modified: modified)

        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title2.bold())
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)

            DiffLinesView(diff: diff)

            HStack {
                Label("Creates a pre-edit backup automatically.", systemImage: "shield.checkered")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply Fix") {
                    onApply()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 720, maxWidth: 860, minHeight: 440, idealHeight: 540)
    }
}
