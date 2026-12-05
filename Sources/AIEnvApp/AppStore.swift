import AIEnvCore
import AppKit
import Foundation
import Observation
import ServiceManagement

public enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case overview
    case scopes
    case compare
    case discover
    case assess
    case tools
    case backups
    case rulesets
    case llmBridge

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .scopes: return "Scopes & Cleanup"
        case .compare: return "Compare"
        case .discover: return "Discover"
        case .assess: return "Assess"
        case .tools: return "Tools"
        case .backups: return "Backups"
        case .rulesets: return "Rulesets"
        case .llmBridge: return "LLM Bridge"
        }
    }

    public var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .scopes: return "square.stack.3d.up"
        case .compare: return "rectangle.split.3x1"
        case .discover: return "flame"
        case .assess: return "sparkles.rectangle.stack"
        case .tools: return "wrench.and.screwdriver"
        case .backups: return "externaldrive.badge.timemachine"
        case .rulesets: return "list.bullet.rectangle.portrait"
        case .llmBridge: return "network"
        }
    }
}

@MainActor
@Observable
public final class AppStore {
    public var selectedSection: AppSection = .overview
    public var selectedToolId: String?

    public var effectiveRuleset: EffectiveRuleset?
    public var scanResult: ScanResult?
    public var projectScopeResult: ProjectScopeScanResult = .empty
    public var centralizationReport: CentralizationReport = .empty
    public var settingsMatrix: SettingsComparisonMatrix = .empty
    public var mcpMatrix: MCPComparisonMatrix = .empty
    public var assetMatrix: AssetComparisonMatrix = .empty
    public var snapshots: [SnapshotRecord] = []
    public var rulesetHistory: [RulesetHistoryEntry] = []
    public var userOverrides: UserRulesetOverrides = .empty
    public var skillStatus: SkillInstallStatus?
    public var detectedCLIs: [DetectedCLIAssessor] = []
    public var instructionInventory: InstructionInventory = .empty
    public var assessmentRuns: [AssessmentRun] = []
    public var isAssessing: Bool = false

    public var trendingRepos: [TrendingRepository] = []
    public var isLoadingTrends: Bool = false
    public var trendErrorMessage: String?

    public var workspaceRoots: [String] = [] {
        didSet {
            UserDefaults.standard.set(workspaceRoots, forKey: Self.workspaceRootsDefaultsKey)
        }
    }

    public var updateCheckResult: AppUpdateCheckResult?
    public var isCheckingUpdates: Bool = false
    public var isUpdatingApp: Bool = false
    public var updateProgressMessage: String = ""

    public var backupRoot: URL {
        didSet {
            UserDefaults.standard.set(backupRoot.path, forKey: Self.backupRootDefaultsKey)
            reloadSnapshots()
        }
    }

    public var isBusy: Bool = false
    public var toastMessage: String?
    public var errorMessage: String?

    public var showingQuickBackupSheet: Bool = false
    public var showingUpdateSheet: Bool = false

    public var showMenuBarIcon: Bool = true {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: Self.showMenuBarIconDefaultsKey)
            if !showMenuBarIcon && NSApp?.activationPolicy() != .regular {
                NSApp?.setActivationPolicy(.regular)
            }
        }
    }

    public var hideDockWhenClosed: Bool = false {
        didSet {
            UserDefaults.standard.set(hideDockWhenClosed, forKey: Self.hideDockWhenClosedDefaultsKey)
        }
    }

    public var watchForChanges: Bool = true {
        didSet {
            UserDefaults.standard.set(watchForChanges, forKey: Self.watchForChangesDefaultsKey)
            updateWatcherState()
        }
    }

    public var launchAtLoginEnabled: Bool = false
    public var recentChanges: [DetectedConfigChange] = []
    public var unreadChangeCount: Int = 0
    public var isWatcherActive: Bool = false
    public private(set) var hasCompletedInitialScan: Bool = false

    private var baselineFingerprint: EnvironmentFingerprint?
    private let fileWatcher = ConfigFileWatcher()
    private var trendCache: [String: (fetchedAt: Date, repos: [TrendingRepository])] = [:]
    private var trendRequestToken: Int = 0

    public static let showMenuBarIconDefaultsKey = "AIEnv.showMenuBarIcon"
    public static let hideDockWhenClosedDefaultsKey = "AIEnv.hideDockWhenClosed"
    private static let watchForChangesDefaultsKey = "AIEnv.watchForChanges"
    private static let backupRootDefaultsKey = "AIEnv.backupRootPath"
    private static let workspaceRootsDefaultsKey = "AIEnv.workspaceRoots"

    public let rulesetManager: RulesetManager
    public let scanner: ScannerService
    public let editor: ConfigEditorService
    public let snapshotService: SnapshotService
    public let assessmentService: CLIAssessmentService
    public let repairService: DiagnosticRepairService
    public let updateService: AppUpdateService
    public let projectScanner: ProjectScopeScanner
    public let centralizationService: AssetCentralizationService
    public let discoverService: GitHubDiscoverService

    public init(
        rulesetManager: RulesetManager = RulesetManager(),
        scanner: ScannerService = ScannerService(),
        editor: ConfigEditorService = ConfigEditorService(),
        snapshotService: SnapshotService = SnapshotService(),
        assessmentService: CLIAssessmentService = CLIAssessmentService(),
        repairService: DiagnosticRepairService = DiagnosticRepairService(),
        updateService: AppUpdateService = AppUpdateService(),
        projectScanner: ProjectScopeScanner = ProjectScopeScanner(),
        centralizationService: AssetCentralizationService = AssetCentralizationService(),
        discoverService: GitHubDiscoverService = GitHubDiscoverService()
    ) {
        self.rulesetManager = rulesetManager
        self.scanner = scanner
        self.editor = editor
        self.snapshotService = snapshotService
        self.assessmentService = assessmentService
        self.repairService = repairService
        self.updateService = updateService
        self.projectScanner = projectScanner
        self.centralizationService = centralizationService
        self.discoverService = discoverService

        if let saved = UserDefaults.standard.string(forKey: Self.backupRootDefaultsKey), !saved.isEmpty {
            self.backupRoot = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            self.backupRoot = SnapshotService.defaultBackupRoot
        }

        if let savedRoots = UserDefaults.standard.stringArray(forKey: Self.workspaceRootsDefaultsKey) {
            self.workspaceRoots = savedRoots
        } else {
            self.workspaceRoots = ProjectScopeScanner.defaultWorkspaceRoots(homeDirectory: scanner.homeDirectory)
        }

        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.showMenuBarIconDefaultsKey) != nil {
            self.showMenuBarIcon = defaults.bool(forKey: Self.showMenuBarIconDefaultsKey)
        } else {
            defaults.set(true, forKey: Self.showMenuBarIconDefaultsKey)
            self.showMenuBarIcon = true
        }
        self.hideDockWhenClosed = defaults.bool(forKey: Self.hideDockWhenClosedDefaultsKey)
        if defaults.object(forKey: Self.watchForChangesDefaultsKey) != nil {
            self.watchForChanges = defaults.bool(forKey: Self.watchForChangesDefaultsKey)
        } else {
            self.watchForChanges = true
        }
        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public var allDiagnostics: [DiagnosticIssue] {
        (scanResult?.diagnostics ?? []) + projectScopeResult.diagnostics
    }

    public var brokenMCPKeys: Set<String> {
        var keys: Set<String> = []
        for issue in allDiagnostics where issue.kind == .brokenMCPCommand && issue.projectPath == nil {
            if let name = issue.mcpServerName {
                keys.insert("\(issue.toolId)::\(name)")
            }
        }
        return keys
    }

    public func brokenMCPReason(toolId: String, serverName: String) -> String? {
        allDiagnostics.first {
            $0.kind == .brokenMCPCommand && $0.projectPath == nil && $0.toolId == toolId && $0.mcpServerName == serverName
        }?.detail
    }

    public func ensureInitialScanLoaded() async {
        guard !hasCompletedInitialScan else { return }
        hasCompletedInitialScan = true
        await refreshAll(detectChanges: false)
        await checkForAppUpdates(silent: true)
        updateWatcherState()
    }

    public func refreshAll(detectChanges: Bool = true) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        let rm = rulesetManager
        let sc = scanner
        let ss = snapshotService
        let asvc = assessmentService
        let ps = projectScanner
        let cs = centralizationService
        let root = backupRoot
        let roots = workspaceRoots

        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                let effective = try rm.loadEffectiveRuleset()
                let overrides = rm.loadUserOverrides()
                let history = rm.listHistory()
                let scan = sc.scan(ruleset: effective)
                let projectScan = ps.scan(userScan: scan, workspaceRoots: roots)
                let centralReport = cs.analyze(scan: scan, kind: .skills)
                let settingsMat = CrossProviderComparator.buildSettingsMatrix(from: scan)
                let mcpMat = CrossProviderComparator.buildMCPMatrix(from: scan)
                let assetMat = CrossProviderComparator.buildAssetMatrix(from: scan)
                let snaps = ss.listSnapshots(in: root)
                let skillStat = LLMIntegrationService.skillInstallationStatus(homeDirectory: sc.homeDirectory)
                let clis = asvc.detectAvailableCLIs()
                let instr = InstructionAnalyzer.analyze(scan: scan, homeDirectory: sc.homeDirectory)
                let runs = asvc.listRuns()
                let fp = ConfigChangeDetector.fingerprint(userScan: scan, projectScan: projectScan)
                return (
                    effective, overrides, history, scan, projectScan, centralReport,
                    settingsMat, mcpMat, assetMat, snaps, skillStat, clis, instr, runs, fp
                )
            }.value

            effectiveRuleset = payload.0
            userOverrides = payload.1
            rulesetHistory = payload.2
            scanResult = payload.3
            projectScopeResult = payload.4
            centralizationReport = payload.5
            settingsMatrix = payload.6
            mcpMatrix = payload.7
            assetMatrix = payload.8
            snapshots = payload.9
            skillStatus = payload.10
            detectedCLIs = payload.11
            instructionInventory = payload.12
            assessmentRuns = payload.13

            let newFingerprint = payload.14
            if detectChanges, let previous = baselineFingerprint {
                let deltas = ConfigChangeDetector.diff(previous: previous, current: newFingerprint)
                if !deltas.isEmpty {
                    let newIds = Set(deltas.map(\.id))
                    let kept = recentChanges.filter { !newIds.contains($0.id) }
                    recentChanges = Array((deltas + kept).prefix(50))
                    unreadChangeCount += deltas.count
                    showToast("Detected \(deltas.count) configuration change(s)")
                }
            }
            baselineFingerprint = newFingerprint

            if selectedToolId == nil {
                selectedToolId = payload.3.installedTools.first?.id ?? payload.3.tools.first?.id
            }
            if watchForChanges {
                updateWatcherState()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateWatcherState() {
        if !watchForChanges {
            fileWatcher.stop()
            isWatcherActive = false
            return
        }
        let paths = ConfigFileWatcher.defaultWatchPaths(
            homeDirectory: scanner.homeDirectory,
            workspaceRoots: workspaceRoots
        )
        fileWatcher.start(paths: paths, debounceSeconds: 2.0) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refreshAll(detectChanges: true)
            }
        }
        isWatcherActive = !paths.isEmpty
    }

    public func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = "Launch at Login failed: \(error.localizedDescription)"
        }
        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    @discardableResult
    public func assessDetectedChanges(
        _ changes: [DetectedConfigChange],
        assessorIds: Set<String>? = nil
    ) async -> [AssessmentRun] {
        guard !changes.isEmpty else { return [] }
        let chosenIds: Set<String>
        if let assessorIds, !assessorIds.isEmpty {
            chosenIds = assessorIds
        } else if let first = detectedCLIs.first {
            chosenIds = [first.id]
        } else {
            errorMessage = "No installed AI CLI detected for assessment."
            return []
        }

        selectedSection = .assess
        unreadChangeCount = 0
        let notes = ConfigChangeDetector.buildAssessmentNotes(for: changes)
        return await runAssessments(assessorIds: chosenIds, focus: .fullSystem, customNotes: notes)
    }

    public func dismissRecentChanges() {
        recentChanges = []
        unreadChangeCount = 0
    }

    public func markChangesRead() {
        unreadChangeCount = 0
    }

    public func reloadSnapshots() {
        let ss = snapshotService
        let root = backupRoot
        Task.detached(priority: .userInitiated) {
            let list = ss.listSnapshots(in: root)
            await MainActor.run {
                self.snapshots = list
            }
        }
    }

    public func openTool(_ toolId: String) {
        selectedToolId = toolId
        selectedSection = .tools
    }

    public func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    // MARK: - Config Editing & MCP

    public func saveEditedConfig(text: String, for item: ScannedItem) async throws {
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            try ed.save(text: text, to: item)
        }.value
        await refreshAll()
        showToast("Saved \(item.rule.label)")
    }

    public func upsertMCPServer(_ draft: MCPServerDraft, into tool: ScannedTool) async throws {
        guard let extractor = tool.rule.mcpExtractors.first(where: \.writable) else {
            throw ConfigEditorError.readOnlyExtractor(tool.rule.name)
        }
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            try ed.upsertMCPServer(draft, into: tool, extractor: extractor)
        }.value
        await refreshAll()
        showToast("Saved MCP '\(draft.name)' in \(tool.rule.name)")
    }

    public func deleteMCPServer(named name: String, from tool: ScannedTool) async throws {
        guard let extractor = tool.rule.mcpExtractors.first(where: \.writable) else {
            throw ConfigEditorError.readOnlyExtractor(tool.rule.name)
        }
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            try ed.deleteMCPServer(named: name, from: tool, extractor: extractor)
        }.value
        await refreshAll()
        showToast("Removed MCP '\(name)' from \(tool.rule.name)")
    }

    public func copyMCPServer(_ entry: MCPServerEntry, to targetTool: ScannedTool) async throws {
        guard let extractor = targetTool.rule.mcpExtractors.first(where: \.writable) else {
            throw ConfigEditorError.readOnlyExtractor(targetTool.rule.name)
        }
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            try ed.copyMCPServer(entry, to: targetTool, targetExtractor: extractor)
        }.value
        await refreshAll()
        showToast("Copied '\(entry.name)' to \(targetTool.rule.name)")
    }

    // MARK: - Snapshots

    public func createSnapshot(label: String, secretMode: SecretMode, toolIds: Set<String>?) async throws -> SnapshotRecord {
        guard let scanResult else {
            throw SnapshotError.nothingSelected
        }
        isBusy = true
        defer { isBusy = false }

        let ss = snapshotService
        let root = backupRoot
        let record = try await Task.detached(priority: .userInitiated) {
            try ss.createSnapshot(
                label: label,
                secretMode: secretMode,
                toolIds: toolIds,
                scanResult: scanResult,
                backupRoot: root
            )
        }.value

        snapshots = snapshotService.listSnapshots(in: backupRoot)
        showToast("Created snapshot '\(record.manifest.label)' (\(record.manifest.entries.count) items)")
        return record
    }

    public func restoreSnapshot(
        _ record: SnapshotRecord,
        selectedEntryIds: Set<String>,
        preserveLocalSecrets: Bool
    ) async throws -> RestoreReport {
        guard let scanResult else {
            throw SnapshotError.nothingSelected
        }
        isBusy = true
        defer { isBusy = false }

        let ss = snapshotService
        let root = backupRoot
        let report = try await Task.detached(priority: .userInitiated) {
            try ss.restoreSnapshot(
                record,
                selectedEntryIds: selectedEntryIds,
                preserveLocalSecrets: preserveLocalSecrets,
                backupRoot: root,
                currentScan: scanResult
            )
        }.value

        await refreshAll()
        showToast("Restored \(report.restoredCount) items (safety backup: \(report.safetySnapshotLabel))")
        return report
    }

    public func deleteSnapshot(_ record: SnapshotRecord) {
        do {
            try snapshotService.deleteSnapshot(record)
            snapshots = snapshotService.listSnapshots(in: backupRoot)
            showToast("Deleted snapshot '\(record.manifest.label)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Rulesets

    public func installRuleset(data: Data, sourceURL: String? = nil) async throws {
        let rm = rulesetManager
        let installed = try await Task.detached(priority: .userInitiated) {
            try rm.installRuleset(data: data, sourceURL: sourceURL)
        }.value
        await refreshAll()
        showToast("Installed ruleset v\(installed.rulesetVersion)")
    }

    public func rollbackRuleset(to entry: RulesetHistoryEntry) async throws {
        let rm = rulesetManager
        let rolled = try await Task.detached(priority: .userInitiated) {
            try rm.rollback(to: entry)
        }.value
        await refreshAll()
        showToast("Rolled back ruleset to v\(rolled.rulesetVersion)")
    }

    public func resetRulesetToBundled() async throws {
        let rm = rulesetManager
        let bundled = try await Task.detached(priority: .userInitiated) {
            try rm.resetToBundled()
        }.value
        await refreshAll()
        showToast("Reset to bundled ruleset v\(bundled.rulesetVersion)")
    }

    public func toggleToolEnabled(toolId: String, enabled: Bool) async {
        var overrides = rulesetManager.loadUserOverrides()
        var disabled = Set(overrides.disabledToolIds)
        if enabled {
            disabled.remove(toolId)
        } else {
            disabled.insert(toolId)
        }
        overrides.disabledToolIds = disabled.sorted()
        do {
            try rulesetManager.saveUserOverrides(overrides)
            await refreshAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addCustomTool(_ tool: ToolRule) async {
        var overrides = rulesetManager.loadUserOverrides()
        overrides.customTools.removeAll { $0.id == tool.id }
        overrides.customTools.append(tool)
        do {
            try rulesetManager.saveUserOverrides(overrides)
            await refreshAll()
            showToast("Added custom tool '\(tool.name)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeCustomTool(id: String) async {
        var overrides = rulesetManager.loadUserOverrides()
        overrides.customTools.removeAll { $0.id == id }
        do {
            try rulesetManager.saveUserOverrides(overrides)
            await refreshAll()
            showToast("Removed custom tool '\(id)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - LLM Bridge (MCP & Skill)

    public func registerAIEnvMCP(in tool: ScannedTool, binaryPath: String) async throws {
        let draft = MCPServerDraft(
            name: "ai-env",
            transport: "stdio",
            command: binaryPath,
            args: [],
            url: "",
            env: [:],
            disabled: false
        )
        try await upsertMCPServer(draft, into: tool)
    }

    public func unregisterAIEnvMCP(from tool: ScannedTool) async throws {
        try await deleteMCPServer(named: "ai-env", from: tool)
    }

    public func registerAIEnvMCPInAllWritableTools(binaryPath: String) async throws {
        let writable = (scanResult?.installedTools ?? []).filter { $0.rule.mcpExtractors.contains(where: \.writable) }
        guard !writable.isEmpty else { return }
        let draft = MCPServerDraft(
            name: "ai-env",
            transport: "stdio",
            command: binaryPath,
            args: [],
            url: "",
            env: [:],
            disabled: false
        )
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            for tool in writable {
                if let extractor = tool.rule.mcpExtractors.first(where: \.writable) {
                    try ed.upsertMCPServer(draft, into: tool, extractor: extractor)
                }
            }
        }.value
        await refreshAll()
        showToast("Registered ai-env MCP in \(writable.count) tools")
    }

    public func installAIEnvSkill(linkClaude: Bool, linkCodex: Bool, linkCursor: Bool) async throws -> SkillInstallResult {
        let home = scanner.homeDirectory
        let result = try await Task.detached(priority: .userInitiated) {
            try LLMIntegrationService.installSkill(
                homeDirectory: home,
                linkToClaude: linkClaude,
                linkToCodex: linkCodex,
                linkToCursor: linkCursor
            )
        }.value
        await refreshAll()
        showToast("Installed AIEnv skill to \(result.skillFilePath)")
        return result
    }

    public func uninstallAIEnvSkill() async throws {
        let home = scanner.homeDirectory
        try await Task.detached(priority: .userInitiated) {
            try LLMIntegrationService.uninstallSkill(homeDirectory: home)
        }.value
        await refreshAll()
        showToast("Uninstalled AIEnv skill")
    }

    // MARK: - System Assessment & Instruction Optimization

    public func runAssessments(
        assessorIds: Set<String>,
        focus: AssessmentFocus,
        customNotes: String
    ) async -> [AssessmentRun] {
        guard let scanResult else { return [] }
        let selected = detectedCLIs.filter { assessorIds.contains($0.id) }
        guard !selected.isEmpty else { return [] }

        isAssessing = true
        defer { isAssessing = false }

        let asvc = assessmentService
        let runs = await Task.detached(priority: .userInitiated) {
            await asvc.runParallelAssessments(
                assessors: selected,
                focus: focus,
                scan: scanResult,
                customNotes: customNotes
            )
        }.value

        assessmentRuns = assessmentService.listRuns()
        let okCount = runs.filter { $0.errorMessage == nil }.count
        showToast("Completed \(okCount)/\(runs.count) CLI assessment(s)")
        return runs
    }

    public func findScannedItem(for proposal: InstructionOptimizationProposal) -> ScannedItem? {
        guard let scan = scanResult else { return nil }
        if let tool = scan.tools.first(where: { $0.id == proposal.toolId }) {
            if let itemId = proposal.itemId, let item = tool.item(withId: itemId), !item.isDirectory {
                return item
            }
            if let byPath = tool.items.first(where: { $0.rule.path == proposal.path }) {
                return byPath
            }
        }
        return scan.tools.flatMap(\.items).first { $0.rule.path == proposal.path }
    }

    public func loadCurrentInstructionText(for proposal: InstructionOptimizationProposal) -> String {
        if let item = findScannedItem(for: proposal),
           let doc = try? editor.loadEditableContent(for: item) {
            return doc.originalText
        }
        let expanded = PathUtilities.expandTilde(proposal.path, homeDirectory: scanner.homeDirectory)
        return (try? String(contentsOf: expanded, encoding: .utf8)) ?? ""
    }

    public func applyInstructionOptimization(_ proposal: InstructionOptimizationProposal) async throws {
        if let item = findScannedItem(for: proposal), !item.isDirectory {
            try await saveEditedConfig(text: proposal.optimizedContent, for: item)
            return
        }

        // Direct path fallback (e.g. a file inside rules/* directory)
        let targetURL = PathUtilities.expandTilde(proposal.path, homeDirectory: scanner.homeDirectory)
        let syntheticRule = ConfigItemRule(
            id: proposal.itemId ?? "instruction-rule",
            label: targetURL.lastPathComponent,
            path: proposal.path,
            kind: .rules,
            format: .markdown
        )
        let syntheticItem = ScannedItem(
            toolId: proposal.toolId,
            rule: syntheticRule,
            resolvedURL: targetURL,
            exists: FileManager.default.fileExists(atPath: targetURL.path),
            isDirectory: false,
            size: 0,
            modifiedAt: nil,
            symlinkInfo: .notSymlink,
            parsedValue: nil,
            parseError: nil,
            children: []
        )
        try await saveEditedConfig(text: proposal.optimizedContent, for: syntheticItem)
    }

    public func deleteAssessmentRun(_ run: AssessmentRun) {
        do {
            try assessmentService.deleteRun(id: run.id)
            assessmentRuns = assessmentService.listRuns()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Diagnostic Repair & App Self-Update

    public func analyzeDiagnostic(_ issue: DiagnosticIssue) -> DiagnosticAnalysis {
        guard let scanResult else {
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [],
                proposedFixes: []
            )
        }
        return repairService.analyze(issue: issue, scan: scanResult)
    }

    public func applyDiagnosticFix(_ fix: DiagnosticFixOption) async throws -> String {
        guard let scanResult else {
            throw DiagnosticRepairError.missingTargetItem(fix.title)
        }
        let rs = repairService
        let ed = editor
        let summary = try await Task.detached(priority: .userInitiated) {
            try rs.applyFix(fix, scan: scanResult, editor: ed)
        }.value
        await refreshAll()
        showToast(summary)
        return summary
    }

    public func runAIDiagnosticAnalysis(
        issue: DiagnosticIssue,
        analysis: DiagnosticAnalysis,
        assessor: DetectedCLIAssessor
    ) async throws -> AIDiagnosticResponse {
        guard let scanResult else {
            throw DiagnosticRepairError.missingTargetItem(issue.title)
        }
        let rs = repairService
        let asvc = assessmentService
        return try await Task.detached(priority: .userInitiated) {
            try await rs.runAIAnalysis(
                issue: issue,
                analysis: analysis,
                scan: scanResult,
                assessor: assessor,
                assessmentService: asvc
            )
        }.value
    }

    public func applyAIFixedFileContent(issue: DiagnosticIssue, newContent: String) async throws {
        guard let scanResult,
              let tool = scanResult.tools.first(where: { $0.id == issue.toolId }),
              let item = (issue.itemId.flatMap { tool.item(withId: $0) }
                ?? issue.path.flatMap { p in tool.items.first(where: { $0.rule.path == p }) }) else {
            throw DiagnosticRepairError.missingTargetItem(issue.path ?? issue.title)
        }
        try await saveEditedConfig(text: newContent, for: item)
    }

    public func checkForAppUpdates(silent: Bool = false) async {
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }

        let svc = updateService
        let info = svc.currentInstalledInfo()
        let result = await Task.detached(priority: .utility) {
            await svc.checkForUpdates(installed: info)
        }.value
        updateCheckResult = result

        if !silent {
            switch result.state {
            case .upToDate:
                showToast("AIEnv is up to date (\(result.installed.shortCommit))")
            case .updateAvailable:
                showToast("Update available: \(result.latestShortCommit ?? "new build")")
            case let .unknown(msg):
                errorMessage = msg
            }
        }
    }

    public func performAppUpdateAndRelaunch() async throws {
        let info = updateService.currentInstalledInfo()
        let targetPath = info.isInstalledInApplications
            ? info.bundlePath
            : AppUpdateService.defaultApplicationsTarget

        isUpdatingApp = true
        updateProgressMessage = "Preparing update..."
        defer {
            isUpdatingApp = false
        }

        let svc = updateService
        let stagedAppURL = try await svc.stageAndBuildUpdate(repoURL: info.repoURL) { stepMessage in
            Task { @MainActor in
                self.updateProgressMessage = stepMessage
            }
        }

        updateProgressMessage = "Installing to \(targetPath) and relaunching..."
        try svc.spawnInstallAndRelaunch(stagedAppURL: stagedAppURL, targetAppPath: targetPath)
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    // MARK: - Scopes, Cleanup, Centralization & Cross-Provider Sync

    public func addWorkspaceRoot(_ url: URL) async {
        let contracted = PathUtilities.contractTilde(url, homeDirectory: scanner.homeDirectory)
        guard !workspaceRoots.contains(contracted) else { return }
        workspaceRoots.append(contracted)
        await refreshAll()
        showToast("Added scan folder \(contracted)")
    }

    public func removeWorkspaceRoot(_ root: String) async {
        workspaceRoots.removeAll { $0 == root }
        await refreshAll()
    }

    public func removeStaleProjectEntry(toolId: String, projectPath: String) async throws {
        guard let scanResult,
              let tool = scanResult.tools.first(where: { $0.id == toolId }) else {
            throw DiagnosticRepairError.missingTargetItem(projectPath)
        }
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            try ed.removeProjectEntry(projectPath: projectPath, from: tool)
        }.value
        await refreshAll()
        showToast("Removed stale project from \(tool.rule.name)")
    }

    public func cleanAllStaleProjectEntries() async throws {
        guard let scanResult else { return }
        let rs = repairService
        let ed = editor
        let pScan = projectScopeResult
        let count = try await Task.detached(priority: .userInitiated) {
            try rs.removeAllStaleProjectEntries(projectScan: pScan, userScan: scanResult, editor: ed)
        }.value
        await refreshAll()
        showToast("Removed \(count) stale project reference(s) (backups saved)")
    }

    public func removeAllBrokenSymlinks() async throws {
        let rs = repairService
        let diags = allDiagnostics
        let count = try await Task.detached(priority: .userInitiated) {
            try rs.removeAllBrokenSymlinks(diagnostics: diags)
        }.value
        await refreshAll()
        showToast("Removed \(count) broken symlink(s)")
    }

    public func syncMCPServerToAllWritableTools(_ source: MCPServerEntry) async throws {
        guard let scanResult else { return }
        let writableTargets = scanResult.installedTools.filter {
            $0.id != source.toolId && $0.rule.mcpExtractors.contains(where: \.writable)
        }
        guard !writableTargets.isEmpty else { return }
        let ed = editor
        try await Task.detached(priority: .userInitiated) {
            for target in writableTargets {
                if let extractor = target.rule.mcpExtractors.first(where: \.writable) {
                    try ed.copyMCPServer(source, to: target, targetExtractor: extractor)
                }
            }
        }.value
        await refreshAll()
        showToast("Synced MCP '\(source.name)' to \(writableTargets.count) tool(s)")
    }

    public func syncSettingAcrossTools(field: SummaryField, value: ConfigValue, targetToolIds: [String]) async throws {
        guard let scanResult else { return }
        let ed = editor
        let updatedCount = try await Task.detached(priority: .userInitiated) {
            var count = 0
            for toolId in targetToolIds {
                guard let tool = scanResult.tools.first(where: { $0.id == toolId }),
                      tool.rule.summaryExtractors.contains(where: { $0.field == field }) else {
                    continue
                }
                try ed.setSummaryValue(value, for: field, in: tool)
                count += 1
            }
            return count
        }.value
        await refreshAll()
        showToast("Applied \(field.displayName) to \(updatedCount) tool(s)")
    }

    public func syncGlobalInstructions(from sourceToolId: String, to targetToolIds: [String], useSymlink: Bool) async throws {
        guard let scanResult,
              let sourceTool = scanResult.tools.first(where: { $0.id == sourceToolId }) else {
            return
        }
        let targetTools = targetToolIds.compactMap { id in scanResult.tools.first(where: { $0.id == id }) }
        let ed = editor
        let home = scanner.homeDirectory
        let count = try await Task.detached(priority: .userInitiated) {
            try ed.syncGlobalInstructions(from: sourceTool, to: targetTools, useSymlink: useSymlink, homeDirectory: home)
        }.value
        await refreshAll()
        showToast(useSymlink
            ? "Linked \(count) global instruction file(s) to ~/.agents/INSTRUCTIONS.md"
            : "Copied global instructions to \(count) tool(s)")
    }

    public func centralizeAsset(assetName: String, sourceToolId: String, targetToolIds: [String]) async throws {
        guard let scanResult else { return }
        let cs = centralizationService
        let res = try await Task.detached(priority: .userInitiated) {
            try cs.centralize(
                assetName: assetName,
                kind: .skills,
                sourceToolId: sourceToolId,
                targetToolIds: targetToolIds,
                scan: scanResult
            )
        }.value
        await refreshAll()
        showToast("Centralized '\(res.assetName)' (\(res.createdLinksCount) symlinks, \(res.replacedCopiesCount) backed up)")
    }

    public func linkAssetToTool(assetName: String, targetToolId: String) async throws {
        guard let scanResult else { return }
        let cs = centralizationService
        let res = try await Task.detached(priority: .userInitiated) {
            try cs.linkAssetToTool(assetName: assetName, kind: .skills, targetToolId: targetToolId, scan: scanResult)
        }.value
        await refreshAll()
        showToast("Linked '\(res.assetName)' (\(res.createdLinksCount) symlink created)")
    }

    public func centralizeAllIdenticalDuplicates() async throws {
        guard let scanResult else { return }
        let cs = centralizationService
        let report = centralizationReport
        let res = try await Task.detached(priority: .userInitiated) {
            try cs.centralizeAllIdenticalDuplicates(report: report, scan: scanResult)
        }.value
        await refreshAll()
        showToast("Centralized \(res.processedCount) skill(s) (\(res.createdLinksCount) symlinks created)")
    }

    public func linkAllHubSkills(to targetToolIds: [String]) async throws {
        guard let scanResult else { return }
        let cs = centralizationService
        let report = centralizationReport
        let res = try await Task.detached(priority: .userInitiated) {
            try cs.linkAllHubSkills(to: targetToolIds, report: report, scan: scanResult)
        }.value
        await refreshAll()
        showToast("Linked \(res.createdLinksCount) skill(s) across \(res.processedCount) asset(s)")
    }

    // MARK: - GitHub Trends, AI Investigation & 1-Click Install

    public func loadTrendingRepositories(
        category: TrendCategory,
        timeframe: TrendTimeframe,
        searchQuery: String,
        forceRefresh: Bool = false
    ) async {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "\(category.rawValue)|\(timeframe.rawValue)|\(trimmedQuery)"

        trendRequestToken += 1
        let requestToken = trendRequestToken

        if !forceRefresh,
           let cached = trendCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < 300 {
            trendingRepos = cached.repos
            trendErrorMessage = nil
            isLoadingTrends = false
            return
        }

        isLoadingTrends = true
        trendErrorMessage = nil
        trendingRepos = []

        let ds = discoverService
        do {
            let repos = try await ds.fetchTrending(category: category, timeframe: timeframe, searchQuery: trimmedQuery)
            guard requestToken == trendRequestToken else { return }
            trendCache[cacheKey] = (Date(), repos)
            trendingRepos = repos
            isLoadingTrends = false
        } catch {
            guard requestToken == trendRequestToken else { return }
            trendErrorMessage = error.localizedDescription
            isLoadingTrends = false
        }
    }

    public func inspectTrendingRepository(_ repo: TrendingRepository) async throws -> RepoInspectionDetail {
        let ds = discoverService
        let current = scanResult
        return try await ds.inspectRepository(repo, currentScan: current)
    }

    public func investigateRepositoryWithAI(
        detail: RepoInspectionDetail,
        assessor: DetectedCLIAssessor
    ) async throws -> RepoAIInvestigation {
        let ds = discoverService
        let asvc = assessmentService
        let current = scanResult
        return try await Task.detached(priority: .userInitiated) {
            try await ds.investigateWithAI(
                detail: detail,
                currentScan: current,
                assessor: assessor,
                assessmentService: asvc
            )
        }.value
    }

    public func installSkillRepo(
        _ repo: TrendingRepository,
        targetToolIds: [String]
    ) async throws -> InstallExecutionResult {
        guard let scanResult else {
            throw GitHubDiscoverError.commandFailed("No scan result available.")
        }
        let ds = discoverService
        let cs = centralizationService
        let res = try await Task.detached(priority: .userInitiated) {
            try await ds.installSkillRepository(repo, targetToolIds: targetToolIds, scan: scanResult, centralization: cs)
        }.value
        await refreshAll()
        showToast(res.summary)
        return res
    }

    public func installDiscoveredMCP(
        _ draft: MCPServerDraft,
        targetToolIds: [String]
    ) async throws -> InstallExecutionResult {
        guard let scanResult else {
            throw GitHubDiscoverError.commandFailed("No scan result available.")
        }
        let ds = discoverService
        let ed = editor
        let res = try await Task.detached(priority: .userInitiated) {
            try ds.installMCPServer(draft, targetToolIds: targetToolIds, scan: scanResult, editor: ed)
        }.value
        await refreshAll()
        showToast(res.summary)
        return res
    }

    public func runDiscoveredCLICommand(_ command: String) async throws -> InstallExecutionResult {
        let ds = discoverService
        let res = try await Task.detached(priority: .userInitiated) {
            try await ds.runCLICommand(command)
        }.value
        await refreshAll()
        showToast(res.summary)
        return res
    }

    public func cloneDiscoveredRepo(_ repo: TrendingRepository, into parentDirectory: URL) async throws -> InstallExecutionResult {
        let ds = discoverService
        let res = try await Task.detached(priority: .userInitiated) {
            try await ds.cloneRepository(repo, into: parentDirectory)
        }.value
        await refreshAll()
        showToast(res.summary)
        return res
    }

    public func revealInFinder(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }
}
