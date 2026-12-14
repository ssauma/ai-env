import AIEnvCore
import AppKit
import SwiftUI

struct SettingsHubView: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Group {
                switch store.selectedSettingsTab {
                case .backups:
                    BackupsView(store: store)
                case .rulesets:
                    RulesetsView(store: store)
                case .llmBridge:
                    LLMBridgeView(store: store)
                case .preferences:
                    PreferencesAndUpdatesView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Settings")
    }

    private var headerBar: some View {
        HStack(spacing: 14) {
            Picker("Settings Workspace", selection: $store.selectedSettingsTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 620)

            Spacer()

            if case .updateAvailable = store.updateCheckResult?.state {
                Button {
                    store.showingUpdateSheet = true
                } label: {
                    StatusBadge(text: "Update Available", color: .green)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

private struct PreferencesAndUpdatesView: View {
    @Bindable var store: AppStore

    var body: some View {
        let info = store.updateService.currentInstalledInfo()

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Preferences & Updates")
                        .font(.largeTitle.bold())
                    Text("Configure workspace scan folders, background watcher, menu-bar residency, and app updates.")
                        .foregroundStyle(.secondary)
                }

                workspaceFoldersCard
                monitoringResidencyCard
                updatesCard(info: info)
            }
            .padding(24)
        }
    }

    private var workspaceFoldersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Workspace Scan Folders")
                        .font(.title3.weight(.semibold))
                    Text("Parent directories scanned for project-level AI harnesses and manifests (Package.swift, package.json, pyproject.toml, Cargo.toml, go.mod, .git).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    pickWorkspaceFolder()
                } label: {
                    Label("Add Scan Folder...", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
            }

            if store.workspaceRoots.isEmpty {
                Text("No workspace scan folders configured. You can still pin individual projects in the Projects workspace.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 8) {
                    ForEach(store.workspaceRoots, id: \.self) { root in
                        let expandedURL = PathUtilities.expandTilde(root, homeDirectory: store.scanner.homeDirectory)
                        let exists = PathUtilities.isDirectory(at: expandedURL)
                        HStack(spacing: 10) {
                            Image(systemName: exists ? "folder.fill" : "folder.badge.questionmark")
                                .foregroundStyle(exists ? .blue : .orange)
                            Text(root)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                            if !exists {
                                StatusBadge(text: "Missing", color: .orange)
                            }
                            Spacer()
                            Button {
                                store.revealInFinder(expandedURL)
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                            .buttonStyle(.plain)
                            .help("Reveal in Finder")

                            Button(role: .destructive) {
                                Task { await store.removeWorkspaceRoot(root) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove scan folder")
                        }
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private var monitoringResidencyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Monitoring & Menu-Bar Residency")
                    .font(.title3.weight(.semibold))
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.isWatcherActive ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text(store.isWatcherActive ? "Watcher Active" : "Watcher Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $store.watchForChanges) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watch Configuration Changes")
                        .font(.subheadline.weight(.medium))
                    Text("Automatically rescan when tool or project harness files change on disk.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            Toggle(isOn: $store.showMenuBarIcon) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show Status Bar Icon")
                        .font(.subheadline.weight(.medium))
                    Text("Keep AIEnv accessible from the macOS menu bar even when the main window is closed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: $store.hideDockWhenClosed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide Dock Icon When Window Closed")
                        .font(.subheadline.weight(.medium))
                    Text("Switch to accessory mode when all windows close (requires Status Bar Icon).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!store.showMenuBarIcon)

            Divider()

            Toggle(isOn: Binding(
                get: { store.launchAtLoginEnabled },
                set: { store.toggleLaunchAtLogin($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch at Login")
                        .font(.subheadline.weight(.medium))
                    Text("Start AIEnv automatically when signing in to macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private func updatesCard(info: InstalledAppVersionInfo) -> some View {
        let result = store.updateCheckResult
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("App Version & Updates")
                        .font(.title3.weight(.semibold))
                    Text("v\(info.version) (\(info.shortCommit)) • \(info.bundlePath)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                if let result {
                    switch result.state {
                    case .upToDate:
                        StatusBadge(text: "Up to Date", color: .green)
                    case .updateAvailable:
                        StatusBadge(text: "Update Available", color: .blue)
                    case .unknown:
                        StatusBadge(text: "Check Failed", color: .orange)
                    }
                }
            }

            if let result {
                HStack(spacing: 10) {
                    if let latest = result.latestShortCommit {
                        Text("Remote main HEAD: \(latest)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text("Last checked: \(result.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case let .unknown(reason) = result.state {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await store.checkForAppUpdates(silent: false) }
                } label: {
                    if store.isCheckingUpdates {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking...")
                        }
                    } else {
                        Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(store.isCheckingUpdates || store.isUpdatingApp)

                Button {
                    store.showingUpdateSheet = true
                } label: {
                    Label("Open App Updater...", systemImage: "arrow.down.app")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }

    private func pickWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Scan Folder"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.addWorkspaceRoot(url) }
        }
    }
}
