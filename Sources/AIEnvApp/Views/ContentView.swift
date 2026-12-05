import AIEnvCore
import SwiftUI

struct ContentView: View {
    @Bindable var store: AppStore

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppSection?>(
                get: { store.selectedSection },
                set: { if let v = $0 { store.selectedSection = v } }
            )) {
                Section("Workspace") {
                    ForEach(AppSection.allCases) { section in
                        HStack {
                            Label(section.title, systemImage: section.systemImage)
                            if section == .scopes && !store.allDiagnostics.isEmpty {
                                Spacer()
                                Text("\(store.allDiagnostics.count)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.orange)
                            } else if section == .assess && store.unreadChangeCount > 0 {
                                Spacer()
                                Text("+\(store.unreadChangeCount)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                        }
                        .tag(section)
                    }
                }

                if let installed = store.scanResult?.installedTools, !installed.isEmpty {
                    Section("Detected Tools (\(installed.count))") {
                        ForEach(installed) { tool in
                            Button {
                                store.openTool(tool.id)
                            } label: {
                                HStack(spacing: 8) {
                                    ToolIconView(
                                        toolId: tool.id,
                                        provider: tool.rule.provider,
                                        fallbackSymbol: tool.rule.symbolName,
                                        size: 18
                                    )
                                    Text(tool.rule.name)
                                        .lineLimit(1)
                                    Spacer()
                                    if tool.errorCount > 0 {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    } else {
                                        Text("\(tool.existingItemCount)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                let info = store.updateService.currentInstalledInfo()
                VStack(alignment: .leading, spacing: 6) {
                    Divider()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isWatcherActive ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 6, height: 6)
                        Text("Ruleset v\(store.effectiveRuleset?.activeVersion ?? "-")")
                            .font(.caption)
                            .fontWeight(.medium)
                        Spacer()
                        Button {
                            store.showMenuBarIcon.toggle()
                        } label: {
                            Image(systemName: store.showMenuBarIcon ? "menubar.rectangle" : "menubar.arrow.up.rectangle")
                                .font(.caption2)
                                .foregroundStyle(store.showMenuBarIcon ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(store.showMenuBarIcon ? "Status Bar Icon: On (click to toggle)" : "Status Bar Icon: Off (click to enable)")
                        if let scanned = store.scanResult?.scannedAt {
                            Text(scanned, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        Text("v\(info.version) (\(info.shortCommit))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            store.showingUpdateSheet = true
                        } label: {
                            if case .updateAvailable = store.updateCheckResult?.state {
                                StatusBadge(text: "Update Available", color: .green)
                            } else {
                                Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 300)
        } detail: {
            Group {
                switch store.selectedSection {
                case .overview:
                    OverviewView(store: store)
                case .scopes:
                    ScopesCleanupView(store: store)
                case .compare:
                    CompareView(store: store)
                case .discover:
                    DiscoverView(store: store)
                case .assess:
                    AssessView(store: store)
                case .tools:
                    ToolsView(store: store)
                case .backups:
                    BackupsView(store: store)
                case .rulesets:
                    RulesetsView(store: store)
                case .llmBridge:
                    LLMBridgeView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.isBusy {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .help("Rescan AI configurations (Cmd+R)")

                Button {
                    store.showingQuickBackupSheet = true
                } label: {
                    Label("Quick Backup", systemImage: "externaldrive.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .help("Create a backup snapshot now (Cmd+B)")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let toast = store.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.callout)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
                .shadow(radius: 6, y: 2)
                .padding(20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .sheet(isPresented: $store.showingQuickBackupSheet) {
            CreateSnapshotSheet(store: store)
        }
        .sheet(isPresented: $store.showingUpdateSheet) {
            AppUpdateSheet(store: store)
        }
        .alert("Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}
