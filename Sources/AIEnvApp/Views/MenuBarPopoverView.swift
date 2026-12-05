import AIEnvCore
import AppKit
import SwiftUI

@MainActor
enum MenuBarIconRenderer {
    static func statusBarImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            let cx = rect.midX
            let cy = rect.midY

            // Outer tilted squircle/diamond border matching AIEnv logo
            let boxSize: CGFloat = 10.6
            let square = NSRect(x: -boxSize / 2, y: -boxSize / 2, width: boxSize, height: boxSize)
            let framePath = NSBezierPath(roundedRect: square, xRadius: 2.6, yRadius: 2.6)
            var t = AffineTransform(translationByX: cx, byY: cy)
            t.rotate(byDegrees: 45)
            framePath.transform(using: t)
            framePath.lineWidth = 1.35
            framePath.stroke()

            // Centered 4-point AI spark inside
            let r: CGFloat = 4.2
            let c: CGFloat = 1.05
            let spark = NSBezierPath()
            spark.move(to: NSPoint(x: cx, y: cy + r))
            spark.curve(
                to: NSPoint(x: cx + r, y: cy),
                controlPoint1: NSPoint(x: cx + c, y: cy + c),
                controlPoint2: NSPoint(x: cx + c, y: cy + c)
            )
            spark.curve(
                to: NSPoint(x: cx, y: cy - r),
                controlPoint1: NSPoint(x: cx + c, y: cy - c),
                controlPoint2: NSPoint(x: cx + c, y: cy - c)
            )
            spark.curve(
                to: NSPoint(x: cx - r, y: cy),
                controlPoint1: NSPoint(x: cx - c, y: cy - c),
                controlPoint2: NSPoint(x: cx - c, y: cy - c)
            )
            spark.curve(
                to: NSPoint(x: cx, y: cy + r),
                controlPoint1: NSPoint(x: cx - c, y: cy + c),
                controlPoint2: NSPoint(x: cx - c, y: cy + c)
            )
            spark.close()
            spark.fill()

            // Orbiting corner dots
            let dotR: CGFloat = 1.15
            let dotPositions = [
                NSPoint(x: cx - 5.2, y: cy + 5.0),
                NSPoint(x: cx + 5.4, y: cy - 4.8)
            ]
            for pt in dotPositions {
                let dotRect = NSRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }
        img.isTemplate = true
        return img
    }
}

struct MenuBarPopoverView: View {
    @Bindable var store: AppStore
    let openMainWindow: () -> Void

    @State private var selectedAssessCLIId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            kpiStripSection

            if !store.recentChanges.isEmpty {
                Divider()
                recentChangesSection
            }

            if store.allDiagnostics.count > 0 || store.centralizationReport.identicalDuplicateCount > 0 {
                Divider()
                quickCleanupSection
            }

            Divider()
            quickNavigationGrid
            Divider()
            residencyTogglesSection
            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 348)
        .task {
            await store.ensureInitialScanLoaded()
            if selectedAssessCLIId.isEmpty, let first = store.detectedCLIs.first {
                selectedAssessCLIId = first.id
            }
        }
        .onChange(of: store.detectedCLIs) { _, newValue in
            if selectedAssessCLIId.isEmpty, let first = newValue.first {
                selectedAssessCLIId = first.id
            }
        }
    }

    private var headerSection: some View {
        let info = store.updateService.currentInstalledInfo()
        return HStack(spacing: 10) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)
            } else {
                Image(systemName: "sparkles.square.filled.on.square")
                    .font(.title2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("AIEnv")
                        .font(.headline)
                    Text("v\(info.version)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.isWatcherActive ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(store.isWatcherActive ? "Watching configs" : "Watcher paused")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                Task { await store.refreshAll(detectChanges: true) }
            } label: {
                if store.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Rescan configurations now")
            .disabled(store.isBusy)

            Button("Open") {
                openMainWindow()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private var kpiStripSection: some View {
        let toolsCount = store.scanResult?.installedTools.count ?? 0
        let totalTools = store.scanResult?.tools.count ?? 0
        let activeProjects = store.projectScopeResult.activeProjects.count
        let dupes = store.centralizationReport.identicalDuplicateCount + store.centralizationReport.divergedDuplicateCount
        let issues = store.allDiagnostics.count

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            MiniStatTile(title: "Tools", value: "\(toolsCount)/\(totalTools)", tint: .blue) {
                store.selectedSection = .tools
                openMainWindow()
            }
            MiniStatTile(title: "Projects", value: "\(activeProjects)", tint: .orange) {
                store.selectedSection = .scopes
                openMainWindow()
            }
            MiniStatTile(title: "Skill Dupes", value: "\(dupes)", tint: dupes > 0 ? .orange : .teal) {
                store.selectedSection = .scopes
                openMainWindow()
            }
            MiniStatTile(title: "Diagnostics", value: "\(issues)", tint: issues > 0 ? .red : .green) {
                store.selectedSection = .scopes
                openMainWindow()
            }
        }
    }

    private var recentChangesSection: some View {
        let actionable = store.recentChanges.filter { $0.changeType != .removed }
        let itemsToAssess = actionable.isEmpty ? store.recentChanges : actionable

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Detected Changes (\(store.recentChanges.count))", systemImage: "bolt.badge.clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("Clear") {
                    store.dismissRecentChanges()
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            VStack(spacing: 5) {
                ForEach(store.recentChanges.prefix(3)) { change in
                    HStack(spacing: 6) {
                        StatusBadge(
                            text: change.changeType.displayName,
                            color: change.changeType == .added ? .green : (change.changeType == .modified ? .orange : .red)
                        )
                        Text(change.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text(change.toolName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 8) {
                if store.detectedCLIs.count > 1 {
                    Picker("CLI", selection: $selectedAssessCLIId) {
                        ForEach(store.detectedCLIs) { cli in
                            Text(cli.name).tag(cli.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 145)
                }

                Button {
                    let chosen: Set<String> = selectedAssessCLIId.isEmpty ? [] : [selectedAssessCLIId]
                    openMainWindow()
                    Task {
                        await store.assessDetectedChanges(itemsToAssess, assessorIds: chosen)
                    }
                } label: {
                    if store.isAssessing {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("Assessing...")
                        }
                    } else {
                        Label("Assess Changes", systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .disabled(store.detectedCLIs.isEmpty || store.isAssessing)
            }
        }
        .padding(9)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var quickCleanupSection: some View {
        let staleCount = store.projectScopeResult.staleProjects.count
        let identicalDupes = store.centralizationReport.identicalDuplicateCount

        return VStack(alignment: .leading, spacing: 6) {
            if staleCount > 0 || identicalDupes > 0 {
                HStack(spacing: 8) {
                    if staleCount > 0 {
                        Button("Clean \(staleCount) Stale") {
                            Task { try? await store.cleanAllStaleProjectEntries() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if identicalDupes > 0 {
                        Button("Centralize \(identicalDupes) Dupes") {
                            Task { try? await store.centralizeAllIdenticalDuplicates() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                }
            }

            ForEach(store.allDiagnostics.prefix(2)) { issue in
                Button {
                    store.selectedSection = .scopes
                    openMainWindow()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                        Text(issue.title)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var quickNavigationGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            quickNavButton("Overview", icon: "square.grid.2x2", section: .overview)
            quickNavButton("Scopes", icon: "square.stack.3d.up", section: .scopes)
            quickNavButton("Compare", icon: "rectangle.split.3x1", section: .compare)
            quickNavButton("Discover", icon: "flame", section: .discover)
            quickNavButton("Assess", icon: "sparkles.rectangle.stack", section: .assess)
            Button {
                openMainWindow()
                store.showingQuickBackupSheet = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "externaldrive.badge.plus")
                        .font(.caption)
                    Text("Backup")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
    }

    private func quickNavButton(_ title: String, icon: String, section: AppSection) -> some View {
        Button {
            store.selectedSection = section
            openMainWindow()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.caption)
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private var residencyTogglesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Watch Config Changes", isOn: $store.watchForChanges)
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Hide Dock When Window Closed", isOn: $store.hideDockWhenClosed)
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Launch at Login", isOn: Binding(
                get: { store.launchAtLoginEnabled },
                set: { store.toggleLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .font(.caption)
    }

    private var footerSection: some View {
        HStack {
            Button("Updates...") {
                openMainWindow()
                store.showingUpdateSheet = true
                Task { await store.checkForAppUpdates(silent: true) }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer()

            Button("Quit AIEnv") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(.red)
        }
    }
}

private struct MiniStatTile: View {
    let title: String
    let value: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.callout.bold().monospacedDigit())
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
