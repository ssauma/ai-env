import AIEnvCore
import AppKit
import SwiftUI

struct BackupsView: View {
    @Bindable var store: AppStore

    @State private var showingCreateSheet: Bool = false
    @State private var inspectingSnapshot: SnapshotRecord?
    @State private var verificationResult: (id: String, result: SnapshotVerificationResult)?
    @State private var snapshotPendingDelete: SnapshotRecord?

    var body: some View {
        VStack(spacing: 0) {
            backupLocationBar
            Divider()
            snapshotListSection
        }
        .navigationTitle("Backups")
        .sheet(isPresented: $showingCreateSheet) {
            CreateSnapshotSheet(store: store)
        }
        .sheet(item: $inspectingSnapshot) { record in
            SnapshotRestoreSheet(store: store, record: record)
        }
        .confirmationDialog(
            "Delete Snapshot?",
            isPresented: Binding(
                get: { snapshotPendingDelete != nil },
                set: { if !$0 { snapshotPendingDelete = nil } }
            ),
            presenting: snapshotPendingDelete
        ) { record in
            Button("Delete '\(record.manifest.label)'", role: .destructive) {
                store.deleteSnapshot(record)
                snapshotPendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                snapshotPendingDelete = nil
            }
        } message: { record in
            Text("This permanently deletes the snapshot folder at \(record.directoryURL.lastPathComponent).")
        }
    }

    private var backupLocationBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Snapshot Archive Folder")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(store.backupRoot.path)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Change Folder...") {
                chooseBackupFolder()
            }
            Button {
                store.revealInFinder(store.backupRoot)
            } label: {
                Image(systemName: "folder")
            }
            .help("Open backup directory in Finder")

            Button {
                showingCreateSheet = true
            } label: {
                Label("Create Snapshot", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var snapshotListSection: some View {
        if store.snapshots.isEmpty {
            ContentUnavailableView(
                "No Backup Snapshots Yet",
                systemImage: "externaldrive.badge.timemachine",
                description: Text("Create a Full snapshot for personal recovery or a Redacted snapshot for safe sharing.")
            )
        } else {
            List {
                ForEach(store.snapshots) { record in
                    HStack(alignment: .center, spacing: 14) {
                        Image(systemName: record.manifest.secretMode == .full ? "lock.shield.fill" : "eye.slash.fill")
                            .font(.title2)
                            .foregroundStyle(record.manifest.secretMode == .full ? .blue : .teal)
                            .frame(width: 32)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(record.manifest.label)
                                    .font(.headline)
                                StatusBadge(
                                    text: record.manifest.secretMode == .full ? "Full" : "Redacted",
                                    color: record.manifest.secretMode == .full ? .blue : .teal
                                )
                                if let ver = verificationResult, ver.id == record.id {
                                    StatusBadge(
                                        text: ver.result.isValid ? "SHA-256 Verified" : "Corrupted",
                                        color: ver.result.isValid ? .green : .red
                                    )
                                }
                            }

                            HStack(spacing: 12) {
                                Text(record.manifest.createdAt.formatted(date: .abbreviated, time: .shortened))
                                Text("•")
                                Text("\(record.manifest.entries.count) entries")
                                Text("•")
                                Text(ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file))
                                Text("•")
                                Text("Ruleset v\(record.manifest.rulesetVersion)")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button("Verify") {
                            let res = store.snapshotService.verifySnapshot(record)
                            verificationResult = (record.id, res)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Diff & Restore...") {
                            inspectingSnapshot = record
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            snapshotPendingDelete = record
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 6)
                }
            }
            .listStyle(.inset)
        }
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Select Backup Folder"
        if panel.runModal() == .OK, let url = panel.url {
            store.backupRoot = url
        }
    }
}

struct CreateSnapshotSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = ""
    @State private var secretMode: SecretMode = .full
    @State private var selectedToolIds: Set<String> = []
    @State private var errorMsg: String?

    private var installedTools: [ScannedTool] {
        store.scanResult?.installedTools ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create Configuration Snapshot")
                .font(.title2.bold())

            TextField("Snapshot Label (e.g. Before MCP Cleanup)", text: $label)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 8) {
                Text("Secret Handling Mode")
                    .font(.headline)

                Picker("Secret Mode", selection: $secretMode) {
                    ForEach(SecretMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(secretMode.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Included Tools (\(selectedToolIds.count)/\(installedTools.count))")
                        .font(.headline)
                    Spacer()
                    Button("All") {
                        selectedToolIds = Set(installedTools.map(\.id))
                    }
                    .buttonStyle(.link)
                    Button("None") {
                        selectedToolIds.removeAll()
                    }
                    .buttonStyle(.link)
                }

                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(installedTools) { tool in
                            Toggle(isOn: Binding(
                                get: { selectedToolIds.contains(tool.id) },
                                set: { isOn in
                                    if isOn { selectedToolIds.insert(tool.id) } else { selectedToolIds.remove(tool.id) }
                                }
                            )) {
                                Text(tool.rule.name)
                                    .lineLimit(1)
                            }
                            .toggleStyle(.checkbox)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                }
                .frame(height: 190)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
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
                Button("Create Snapshot") {
                    create()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedToolIds.isEmpty || store.isBusy)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 470)
        .onAppear {
            selectedToolIds = Set(installedTools.map(\.id))
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            label = "Backup \(formatter.string(from: Date()))"
        }
    }

    private func create() {
        errorMsg = nil
        Task {
            do {
                _ = try await store.createSnapshot(label: label, secretMode: secretMode, toolIds: selectedToolIds)
                dismiss()
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }
}

private struct SnapshotRestoreSheet: View {
    @Bindable var store: AppStore
    let record: SnapshotRecord

    @Environment(\.dismiss) private var dismiss

    @State private var verification: SnapshotVerificationResult?
    @State private var diffs: [SnapshotEntryDiff] = []
    @State private var selectedEntryIds: Set<String> = []
    @State private var selectedDiffId: String?
    @State private var showOnlyChanged: Bool = true
    @State private var preserveLocalSecrets: Bool = true
    @State private var restoreReport: RestoreReport?
    @State private var errorMsg: String?

    private var visibleDiffs: [SnapshotEntryDiff] {
        showOnlyChanged ? diffs.filter { $0.status != .unchanged } : diffs
    }

    private var activeDiff: SnapshotEntryDiff? {
        if let selectedDiffId, let match = visibleDiffs.first(where: { $0.id == selectedDiffId }) {
            return match
        }
        return visibleDiffs.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Inspect & Restore: \(record.manifest.label)")
                        .font(.title2.bold())
                    Text("Created \(record.manifest.createdAt.formatted(date: .abbreviated, time: .shortened)) • Mode: \(record.manifest.secretMode.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let verification {
                    StatusBadge(
                        text: verification.isValid ? "Integrity OK (\(verification.checkedFiles) files)" : "Integrity Failed",
                        color: verification.isValid ? .green : .red
                    )
                }
            }

            if let report = restoreReport {
                restoreSuccessBanner(report)
            } else {
                HStack(spacing: 14) {
                    Toggle("Only Changed / Missing", isOn: $showOnlyChanged)
                        .toggleStyle(.switch)
                        .controlSize(.small)

                    if record.manifest.secretMode == .redacted {
                        Toggle("Preserve Local Secrets (<REDACTED>)", isOn: $preserveLocalSecrets)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    Spacer()

                    Button("Select All Visible") {
                        selectedEntryIds.formUnion(visibleDiffs.map(\.id))
                    }
                    .buttonStyle(.link)
                    Button("Clear") {
                        selectedEntryIds.removeAll()
                    }
                    .buttonStyle(.link)
                }

                HSplitView {
                    List(visibleDiffs, selection: $selectedDiffId) { item in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { selectedEntryIds.contains(item.id) },
                                set: { isOn in
                                    if isOn { selectedEntryIds.insert(item.id) } else { selectedEntryIds.remove(item.id) }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.entry.originalPath)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                Text(item.entry.toolName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            diffStatusBadge(item.status)
                        }
                        .tag(item.id)
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 220, idealWidth: 300)

                    Group {
                        if let diff = activeDiff {
                            if let lineDiff = diff.diffResult, lineDiff.hasChanges {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Local vs Snapshot Diff (\(diff.entry.originalPath))")
                                        .font(.caption.weight(.semibold))
                                    DiffLinesView(diff: lineDiff)
                                }
                                .padding(.leading, 8)
                            } else {
                                ContentUnavailableView(
                                    diff.status == .unchanged ? "Identical to Local File" : "Binary or Symlink Entry",
                                    systemImage: "doc.text",
                                    description: Text(diff.entry.entryKind == .symlink
                                        ? "Symlink target: \(diff.entry.symlinkTarget ?? "")"
                                        : "Status: \(diff.status.rawValue)")
                                )
                            }
                        } else {
                            ContentUnavailableView("No Differences", systemImage: "checkmark.circle")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Label("Restoring automatically creates a 'pre-restore-*' safety snapshot first.", systemImage: "shield.lefthalf.filled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                if restoreReport == nil {
                    Button("Restore Selected (\(selectedEntryIds.count))") {
                        performRestore()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedEntryIds.isEmpty || verification?.isValid == false || store.isBusy)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 820, maxWidth: 1040, minHeight: 460, idealHeight: 620)
        .task {
            let ss = store.snapshotService
            let rec = record
            let (ver, computedDiffs) = await Task.detached(priority: .userInitiated) {
                (ss.verifySnapshot(rec), ss.diffSnapshot(rec))
            }.value
            verification = ver
            diffs = computedDiffs
            selectedEntryIds = Set(computedDiffs.filter { $0.status != .unchanged }.map(\.id))
            selectedDiffId = computedDiffs.first(where: { $0.status != .unchanged })?.id ?? computedDiffs.first?.id
        }
    }

    @ViewBuilder
    private func diffStatusBadge(_ status: SnapshotDiffStatus) -> some View {
        switch status {
        case .unchanged: StatusBadge(text: "Same", color: .secondary)
        case .modified: StatusBadge(text: "Modified", color: .orange)
        case .missingLocally: StatusBadge(text: "Missing", color: .blue)
        case .symlinkChanged: StatusBadge(text: "Symlink", color: .purple)
        }
    }

    private func restoreSuccessBanner(_ report: RestoreReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Restore Completed")
                        .font(.headline)
                    Text("Restored \(report.restoredCount) items • Safety backup created: \(report.safetySnapshotLabel)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if !report.failures.isEmpty {
                Text("Failures (\(report.failures.count)):")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                ForEach(report.failures) { fail in
                    Text("• \(fail.path): \(fail.reason)")
                        .font(.caption.monospaced())
                }
            }
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private func performRestore() {
        errorMsg = nil
        Task {
            do {
                restoreReport = try await store.restoreSnapshot(
                    record,
                    selectedEntryIds: selectedEntryIds,
                    preserveLocalSecrets: preserveLocalSecrets
                )
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }
}
