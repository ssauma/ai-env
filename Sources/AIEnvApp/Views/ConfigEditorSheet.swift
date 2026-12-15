import AIEnvCore
import SwiftUI

struct ConfigEditorSheet: View {
    @Bindable var store: AppStore
    let item: ScannedItem

    @Environment(\.dismiss) private var dismiss

    @State private var originalText: String = ""
    @State private var editedText: String = ""
    @State private var validation: SyntaxValidationResult = .valid
    @State private var showingDiffPreview: Bool = false
    @State private var loadError: String?
    @State private var saveError: String?

    private var formatDisplayLabel: String {
        if item.rule.format == .json && item.rule.allowJSONC {
            return "JSONC"
        }
        return item.rule.format.rawValue.uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.rule.label)
                        .font(.title2.bold())
                    Text("\(item.rule.path) • \(formatDisplayLabel)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                validationBadge
            }

            if let loadError {
                ContentUnavailableView(
                    "Unable to Open File",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
            } else if showingDiffPreview {
                diffPreviewPane
            } else {
                TextEditor(text: $editedText)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(validation.isValid ? Color.primary.opacity(0.15) : Color.red.opacity(0.6), lineWidth: 1)
                    )
                    .onChange(of: editedText) { _, newValue in
                        validation = store.editor.validate(text: newValue, for: item)
                    }
            }

            if let saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if item.rule.plistDomain != nil {
                    Label("Saves atomically & syncs macOS cfprefsd", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Creates pre-edit backup before saving atomically", systemImage: "shield.checkered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                if showingDiffPreview {
                    Button("Back to Editor") {
                        showingDiffPreview = false
                    }
                    Button("Confirm & Save") {
                        commitSave()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validation.isValid)
                } else {
                    Button("Preview Diff & Save") {
                        showingDiffPreview = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validation.isValid || editedText == originalText)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 540, idealWidth: 760, maxWidth: 920, minHeight: 460, idealHeight: 600)
        .task {
            do {
                let doc = try store.editor.loadEditableContent(for: item)
                originalText = doc.originalText
                editedText = doc.originalText
                validation = store.editor.validate(text: doc.originalText, for: item)
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var validationBadge: some View {
        if validation.isValid {
            StatusBadge(text: "Valid \(formatDisplayLabel)", color: .green)
        } else {
            let lineText = validation.line.map { "Line \($0): " } ?? ""
            StatusBadge(text: "\(lineText)\(validation.message ?? "Invalid syntax")", color: .red)
        }
    }

    private var diffPreviewPane: some View {
        let diff = store.editor.diff(original: originalText, modified: editedText)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Changes Preview")
                    .font(.headline)
                Spacer()
                Text("+\(diff.addedCount) / -\(diff.removedCount)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            DiffLinesView(diff: diff)
        }
    }

    private func commitSave() {
        saveError = nil
        Task {
            do {
                try await store.saveEditedConfig(text: editedText, for: item)
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

struct DiffLinesView: View {
    let diff: DiffResult

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(diff.lines) { line in
                    HStack(spacing: 8) {
                        Text(line.oldLineNumber.map(String.init) ?? "")
                            .frame(width: 34, alignment: .trailing)
                            .foregroundStyle(.tertiary)
                        Text(line.newLineNumber.map(String.init) ?? "")
                            .frame(width: 34, alignment: .trailing)
                            .foregroundStyle(.tertiary)
                        Text(line.prefixSymbol)
                            .fontWeight(.bold)
                            .foregroundStyle(prefixColor(for: line.kind))
                        Text(line.text.isEmpty ? " " : line.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(rowBackground(for: line.kind))
                }
            }
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private func prefixColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .context: return .secondary
        }
    }

    private func rowBackground(for kind: DiffLineKind) -> Color {
        switch kind {
        case .added: return Color.green.opacity(0.12)
        case .removed: return Color.red.opacity(0.12)
        case .context: return Color.clear
        }
    }
}
