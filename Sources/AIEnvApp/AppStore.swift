import AIEnvCore
import AppKit
import Foundation
import Observation
import ServiceManagement

public enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case overview
    case projects
    case environment
    case discover
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .projects: return "Projects"
        case .environment: return "Environment"
        case .discover: return "Discover"
        case .settings: return "Settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .projects: return "folder.badge.gearshape"
        case .environment: return "wrench.and.screwdriver"
        case .discover: return "flame"
        case .settings: return "gearshape"
        }
    }
}

public enum ProjectsTab: String, CaseIterable, Identifiable, Sendable {
    case structure = "Harness Structure"
    case assess = "Assess"
    case improve = "Improve"

    public var id: String { rawValue }
}

public enum EnvironmentTab: String, CaseIterable, Identifiable, Sendable {
    case tools = "Tools & Configs"
    case compare = "Compare & Sync"
    case cleanup = "Cleanup & Instructions"

    public var id: String { rawValue }
}

public enum CleanupSubTab: String, CaseIterable, Identifiable, Sendable {
    case diagnostics = "Diagnostics & Repair"
    case centralize = "Skill Centralization"
    case instructions = "Global Instructions & AI Audit"

    public var id: String { rawValue }
}

public enum CompareTab: String, CaseIterable, Identifiable, Sendable {
    case settings = "Settings & Models"
    case mcp = "MCP Hub & Drift"
    case assets = "Skills & Rules"

    public var id: String { rawValue }
}

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case backups = "Backups & Restore"
    case rulesets = "Rulesets & Tools"
    case llmBridge = "LLM Bridge"
    case preferences = "Preferences & Updates"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class AppStore {
    public var selectedSection: AppSection = .overview
    public var selectedProjectTab: ProjectsTab = .structure
    public var selectedEnvironmentTab: EnvironmentTab = .tools
    public var selectedCleanupSubTab: CleanupSubTab = .diagnostics
    public var selectedCompareTab: CompareTab = .mcp
    public var selectedSettingsTab: SettingsTab = .backups

    public var selectedToolId: String?
    public var selectedProjectPath: String?

    public var effectiveRuleset: EffectiveRuleset?
    public var scanResult: ScanResult?
    public var projectScopeResult: ProjectScopeScanResult = .empty
    public var projectRegistryData: ProjectRegistryData = .empty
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

    // R3 & R4 per-project cached state
    public var projectAssessments: [String: ProjectHarnessAssessment] = [:]
    public var projectPlans: [String: HarnessImprovementPlan] = [:]
    public var projectRollbackBatches: [String: [HarnessRollbackBatch]] = [:]
    public private(set) var cachedInferredGoalProfiles: [String: ProjectGoalProfile] = [:]
    public private(set) var cachedInstructionTokenCounts: [String: Int] = [:]
    public var isAssessingProject: Bool = false
    public var isImprovingProject: Bool = false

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
    public private(set) var isRefreshing: Bool = false
    public var isActivityInProgress: Bool { isBusy || isRefreshing }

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
    private var pendingRefresh: Bool = false
    private var pendingRefreshNeedsChangeDetection: Bool = false
    private var toastTask: Task<Void, Never>?
    private var snapshotReloadTask: Task<Void, Never>?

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
    public let projectRegistry: ProjectRegistryService
    public let projectScanner: ProjectScopeScanner
    public let centralizationService: AssetCentralizationService
    public let discoverService: GitHubDiscoverService
    public let harnessAssessor: HarnessAssessmentService
    public let harnessGoalInference: HarnessGoalInferenceService
    public let harnessImprover: HarnessImprovementService

    public init(
        rulesetManager: RulesetManager = RulesetManager(),
        scanner: ScannerService = ScannerService(),
        editor: ConfigEditorService = ConfigEditorService(),
        snapshotService: SnapshotService = SnapshotService(),
        assessmentService: CLIAssessmentService = CLIAssessmentService(),
        repairService: DiagnosticRepairService = DiagnosticRepairService(),
        updateService: AppUpdateService = AppUpdateService(),
        projectRegistry: ProjectRegistryService = ProjectRegistryService(),
        projectScanner: ProjectScopeScanner = ProjectScopeScanner(),
        centralizationService: AssetCentralizationService = AssetCentralizationService(),
        discoverService: GitHubDiscoverService = GitHubDiscoverService(),
        harnessAssessor: HarnessAssessmentService = HarnessAssessmentService(),
        harnessGoalInference: HarnessGoalInferenceService = HarnessGoalInferenceService(),
        harnessImprover: HarnessImprovementService = HarnessImprovementService()
    ) {
        self.rulesetManager = rulesetManager
        self.scanner = scanner
        self.editor = editor
        self.snapshotService = snapshotService
        self.assessmentService = assessmentService
        self.repairService = repairService
        self.updateService = updateService
        self.projectRegistry = projectRegistry
        self.projectScanner = projectScanner
        self.centralizationService = centralizationService
        self.discoverService = discoverService
        self.harnessAssessor = harnessAssessor
        self.harnessGoalInference = harnessGoalInference
        self.harnessImprover = harnessImprover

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

    public var userDiagnostics: [DiagnosticIssue] {
        scanResult?.diagnostics ?? []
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
        if isRefreshing {
            pendingRefresh = true
            if detectChanges {
                pendingRefreshNeedsChangeDetection = true
            }
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        var shouldDetectChanges = detectChanges
        while true {
            let rm = rulesetManager
            let sc = scanner
            let ss = snapshotService
            let asvc = assessmentService
            let reg = projectRegistry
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
                    let registryData = reg.load()
                    let projectScan = ps.scan(userScan: scan, workspaceRoots: roots, registry: registryData)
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
                        effective, overrides, history, scan, registryData, projectScan, centralReport,
                        settingsMat, mcpMat, assetMat, snaps, skillStat, clis, instr, runs, fp
                    )
                }.value

                effectiveRuleset = payload.0
                userOverrides = payload.1
                rulesetHistory = payload.2
                scanResult = payload.3
                projectRegistryData = payload.4
                projectScopeResult = payload.5
                cachedInferredGoalProfiles.removeAll()
                cachedInstructionTokenCounts.removeAll()
                centralizationReport = payload.6
                settingsMatrix = payload.7
                mcpMatrix = payload.8
                assetMatrix = payload.9
                snapshots = payload.10
                skillStatus = payload.11
                detectedCLIs = payload.12
                instructionInventory = payload.13
                assessmentRuns = payload.14

                let newFingerprint = payload.15
                if shouldDetectChanges, let previous = baselineFingerprint {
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
                if let currentProj = selectedProjectPath,
                   !payload.5.projects.contains(where: { $0.path == currentProj }) {
                    selectedProjectPath = payload.5.projects.first?.path
                } else if selectedProjectPath == nil {
                    selectedProjectPath = payload.5.projects.first?.path
                }

                if watchForChanges {
                    updateWatcherState()
                }
            } catch {
                errorMessage = error.localizedDescription
            }

            if pendingRefresh {
                shouldDetectChanges = pendingRefreshNeedsChangeDetection
                pendingRefresh = false
                pendingRefreshNeedsChangeDetection = false
                continue
            }
            break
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

        selectedSection = .environment
        selectedEnvironmentTab = .cleanup
        selectedCleanupSubTab = .instructions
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
        snapshotReloadTask?.cancel()
        let ss = snapshotService
        let root = backupRoot
        snapshotReloadTask = Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) {
                ss.listSnapshots(in: root)
            }.value
            guard !Task.isCancelled else { return }
            self?.snapshots = list
        }
    }

    // MARK: - Consolidated Navigation Helpers

    public func openTool(_ toolId: String) {
        selectedToolId = toolId
        selectedEnvironmentTab = .tools
        selectedSection = .environment
    }

    public func openCompare(tab: CompareTab = .mcp) {
        selectedCompareTab = tab
        selectedEnvironmentTab = .compare
        selectedSection = .environment
    }

    public func openCleanup(subTab: CleanupSubTab = .diagnostics) {
        selectedCleanupSubTab = subTab
        selectedEnvironmentTab = .cleanup
        selectedSection = .environment
    }

    public func openProject(_ path: String? = nil, tab: ProjectsTab = .structure) {
        if let path {
            selectedProjectPath = path
        }
        selectedProjectTab = tab
        selectedSection = .projects
    }

    public func openSettings(_ tab: SettingsTab) {
        selectedSettingsTab = tab
        selectedSection = .settings
    }

    public func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(3.5))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    // MARK: - Project Registry, Harness Assessment (R3) & Improvement (R4)

    public func registerProject(at url: URL) async {
        let reg = projectRegistry
        let stdPath = url.standardizedFileURL.path
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try reg.registerProject(at: url)
            }.value
            projectRegistryData = updated
            selectedProjectPath = stdPath
            await refreshAll(detectChanges: false)
            if let matched = projectScopeResult.projects.first(where: {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdPath
            }) {
                selectedProjectPath = matched.path
            }
            showToast("Added project '\(url.lastPathComponent)'")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeProjectFromList(_ project: DiscoveredProject) async {
        let reg = projectRegistry
        let targetPath = project.path
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try reg.removeProject(path: targetPath, suppressWorkspaceDiscovery: true)
            }.value
            projectRegistryData = updated
            projectAssessments.removeValue(forKey: targetPath)
            projectPlans.removeValue(forKey: targetPath)
            if selectedProjectPath == targetPath {
                selectedProjectPath = nil
            }
            await refreshAll(detectChanges: false)
            showToast("Removed '\(project.name)' from project list (files on disk untouched)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func goalProfile(for project: DiscoveredProject) -> ProjectGoalProfile {
        let stdPath = PathUtilities.expandTilde(project.path, homeDirectory: scanner.homeDirectory).standardizedFileURL.path
        if let saved = projectRegistryData.goalProfiles[project.path] ?? projectRegistryData.goalProfiles[stdPath] {
            return saved
        }
        if let cached = cachedInferredGoalProfiles[project.path] ?? cachedInferredGoalProfiles[stdPath] {
            return cached
        }
        return ProjectGoalProfile(projectPath: project.path)
    }

    public func resolveGoalProfile(for project: DiscoveredProject) async -> ProjectGoalProfile {
        let stdPath = PathUtilities.expandTilde(project.path, homeDirectory: scanner.homeDirectory).standardizedFileURL.path
        if let saved = projectRegistryData.goalProfiles[project.path] ?? projectRegistryData.goalProfiles[stdPath] {
            return saved
        }
        if let cached = cachedInferredGoalProfiles[project.path] ?? cachedInferredGoalProfiles[stdPath] {
            return cached
        }
        let inferred = await inferGoalProfile(for: project)
        cachedInferredGoalProfiles[project.path] = inferred
        return inferred
    }

    public func prepareProjectMetadata(for project: DiscoveredProject) async {
        let stdPath = PathUtilities.expandTilde(project.path, homeDirectory: scanner.homeDirectory).standardizedFileURL.path
        let hasSaved = (projectRegistryData.goalProfiles[project.path] ?? projectRegistryData.goalProfiles[stdPath]) != nil
        let needsInference = !hasSaved && cachedInferredGoalProfiles[project.path] == nil
        let needsTokens = cachedInstructionTokenCounts[project.path] == nil
        guard needsInference || needsTokens else { return }

        let inferenceService = harnessGoalInference
        let homeDir = scanner.homeDirectory
        let (inferred, tokenTotal) = await Task.detached(priority: .userInitiated) {
            let inferredProfile = needsInference ? inferenceService.inferGoalProfile(for: project) : nil
            let tokens: Int?
            if needsTokens {
                let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
                let agentsHubURL = homeDir.appendingPathComponent(".agents", isDirectory: true).standardizedFileURL
                var total = 0
                for item in project.instructionItems where item.format != .directory && !item.componentStatus.isError {
                    let resolvedTarget = item.symlinkInfo.isSymlink ? item.resolvedURL.resolvingSymlinksInPath() : item.resolvedURL
                    guard PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                        || PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL) else {
                        continue
                    }
                    if let text = try? PathUtilities.safeReadString(at: item.resolvedURL, maxBytes: 512_000) {
                        total += InstructionAnalyzer.estimateTokenCount(for: text)
                    }
                }
                tokens = total
            } else {
                tokens = nil
            }
            return (inferredProfile, tokens)
        }.value

        if let inferred {
            cachedInferredGoalProfiles[project.path] = inferred
        }
        if let tokenTotal {
            cachedInstructionTokenCounts[project.path] = tokenTotal
        }
    }

    public func inferGoalProfile(for project: DiscoveredProject) async -> ProjectGoalProfile {
        let svc = harnessGoalInference
        return await Task.detached(priority: .userInitiated) {
            svc.inferGoalProfile(for: project)
        }.value
    }

    public func saveGoalProfile(_ profile: ProjectGoalProfile) async throws {
        let reg = projectRegistry
        let reloaded = try await Task.detached(priority: .userInitiated) {
            try reg.saveGoalProfile(profile)
            return reg.load()
        }.value
        projectRegistryData = reloaded
        if let project = projectScopeResult.projects.first(where: {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == URL(fileURLWithPath: profile.projectPath).standardizedFileURL.path
        }) {
            _ = await assessProject(project)
        }
        showToast("Saved goal profile")
    }

    @discardableResult
    public func assessProject(_ project: DiscoveredProject) async -> ProjectHarnessAssessment {
        isAssessingProject = true
        defer { isAssessingProject = false }

        let assessor = harnessAssessor
        let baseline = scanResult ?? ScanResult(scannedAt: Date(), rulesetVersion: "-", tools: [], mcpServers: [], diagnostics: [])
        let profile = await resolveGoalProfile(for: project)
        let existingSupplement = projectAssessments[project.path]?.aiSupplement

        var assessment = await Task.detached(priority: .userInitiated) {
            assessor.assess(project: project, userScan: baseline, goalProfile: profile)
        }.value
        assessment.aiSupplement = existingSupplement
        projectAssessments[project.path] = assessment
        return assessment
    }

    public func runProjectAIDeepAudit(
        for project: DiscoveredProject,
        assessor: DetectedCLIAssessor,
        customNotes: String = ""
    ) async throws -> AssessmentRun {
        let currentAssessment: ProjectHarnessAssessment
        if let existing = projectAssessments[project.path] {
            currentAssessment = existing
        } else {
            currentAssessment = await assessProject(project)
        }

        isAssessingProject = true
        defer { isAssessingProject = false }

        let profile = await resolveGoalProfile(for: project)
        let asvc = assessmentService
        let homeDir = scanner.homeDirectory

        let run = try await Task.detached(priority: .userInitiated) {
            let start = Date()
            let payload = Self.buildRedactedProjectAuditPayload(
                project: project,
                assessment: currentAssessment,
                goalProfile: profile,
                homeDirectory: homeDir
            )
            let notesSection = customNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ""
                : "\nAdditional Focus Notes:\n\(SecretRedactor.redactInlineSecrets(customNotes))\n"

            let prompt = """
            You are an expert macOS AI harness auditor reviewing a single software project's AI coding harness (secrets have been redacted).
            \(notesSection)
            Review the deterministic assessment, instruction files, MCP configuration (env key names only), hooks/settings, and project goals below.
            Provide concise, concrete recommendations aligned with the project's verification commands and security constraints.
            Return ONLY valid JSON matching:
            ```json
            {
              "overallScore": 85,
              "summary": "Concise executive summary of this project's harness.",
              "categories": [
                { "name": "Integrity & Security", "score": 90, "summary": "..." },
                { "name": "Goal Alignment", "score": 80, "summary": "..." }
              ],
              "findings": [
                {
                  "severity": "medium",
                  "category": "Goal Alignment",
                  "title": "...",
                  "detail": "...",
                  "affectedPaths": ["CLAUDE.md"],
                  "recommendation": "..."
                }
              ],
              "instructionOptimizations": [],
              "actionPlan": [
                { "priority": 1, "title": "...", "detail": "..." }
              ]
            }
            ```

            PROJECT HARNESS PAYLOAD:
            \(payload)
            """

            let scratchDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("aienv-project-audit-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratchDir) }

            let invocation = asvc.buildInvocation(for: assessor, prompt: prompt, workingDirectory: scratchDir)
            let output = try await asvc.processExecutor(invocation, 120)
            let duration = Date().timeIntervalSince(start)

            guard output.exitCode == 0 else {
                let errText = output.stderr.isEmpty ? output.stdout : output.stderr
                throw CLIAssessmentError.nonZeroExit(code: output.exitCode, message: SecretRedactor.redactInlineSecrets(errText))
            }
            let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIAssessmentError.emptyOutput
            }
            let report = asvc.parseAssessmentOutput(SecretRedactor.redactInlineSecrets(trimmed))
            return AssessmentRun(
                assessorId: assessor.id,
                assessorName: assessor.name,
                provider: assessor.provider,
                focus: .fullSystem,
                durationSeconds: duration,
                report: report
            )
        }.value

        var updated = projectAssessments[project.path] ?? currentAssessment
        updated.aiSupplement = run
        projectAssessments[project.path] = updated
        showToast("Completed AI Deep Audit for \(project.name)")
        return run
    }

    public func applyProjectAutoFix(_ kind: HarnessAutoFixKind, project: DiscoveredProject) async throws {
        switch kind {
        case let .removeBrokenSymlink(path):
            let rs = repairService
            let fix = DiagnosticFixOption(
                title: "Remove Broken Symlink",
                description: "",
                isDestructive: true,
                action: .removeBrokenSymlink(path: path)
            )
            let scan = scanResult ?? ScanResult(scannedAt: Date(), rulesetVersion: "-", tools: [], mcpServers: [], diagnostics: [])
            let ed = editor
            _ = try await Task.detached(priority: .userInitiated) {
                try rs.applyFix(fix, scan: scan, editor: ed)
            }.value
            await refreshAll(detectChanges: false)
            if let refreshed = projectScopeResult.projects.first(where: { $0.path == project.path }) {
                _ = await assessProject(refreshed)
            }
            showToast("Removed broken symlink")

        case let .convertJSONCToStrictJSON(path):
            let url = URL(fileURLWithPath: path)
            let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
            guard PathUtilities.isWithinDirectory(url, root: projectURL) else {
                throw HarnessImprovementError.symlinkEscapeBlocked(path: path)
            }
            guard let item = project.items.first(where: { $0.resolvedURL.standardizedFileURL.path == url.standardizedFileURL.path }) else {
                throw ConfigEditorError.missingTargetItem(path)
            }
            let ed = editor
            try await Task.detached(priority: .userInitiated) {
                let raw = try PathUtilities.safeReadString(at: url)
                let parsed = try JSONCodec.parse(raw, allowJSONC: true)
                let strictText = try JSONCodec.encodeString(parsed, prettyPrinted: true)
                let strictRule = ConfigItemRule(
                    id: "project::\(item.relativePath)",
                    label: item.relativePath,
                    path: url.path,
                    kind: item.kind,
                    format: .json,
                    allowJSONC: false
                )
                let strictItem = ScannedItem(
                    toolId: item.toolId,
                    rule: strictRule,
                    resolvedURL: url,
                    exists: true,
                    isDirectory: false,
                    size: item.size,
                    modifiedAt: item.modifiedAt,
                    symlinkInfo: item.symlinkInfo,
                    parsedValue: parsed,
                    parseError: nil,
                    children: []
                )
                try ed.save(text: strictText, to: strictItem)
            }.value
            await refreshAll(detectChanges: false)
            if let refreshed = projectScopeResult.projects.first(where: { $0.path == project.path }) {
                _ = await assessProject(refreshed)
            }
            showToast("Converted \(item.relativePath) to strict JSON")

        case let .removeStaleProjectEntry(toolId, projectPath):
            try await removeStaleProjectEntry(toolId: toolId, projectPath: projectPath)

        case .openGoalImprovement:
            selectedProjectPath = project.path
            selectedProjectTab = .improve
            selectedSection = .projects
            let profile = await resolveGoalProfile(for: project)
            _ = await generateImprovementPlan(for: project, goalProfile: profile)
        }
    }

    @discardableResult
    public func generateImprovementPlan(
        for project: DiscoveredProject,
        goalProfile: ProjectGoalProfile
    ) async -> HarnessImprovementPlan {
        isImprovingProject = true
        defer { isImprovingProject = false }

        let assessment: ProjectHarnessAssessment
        if let existing = projectAssessments[project.path] {
            assessment = existing
        } else {
            assessment = await assessProject(project)
        }

        let improver = harnessImprover
        let baseline = scanResult ?? ScanResult(scannedAt: Date(), rulesetVersion: "-", tools: [], mcpServers: [], diagnostics: [])

        let (plan, batches) = await Task.detached(priority: .userInitiated) {
            let generated = improver.generatePlan(
                project: project,
                assessment: assessment,
                goalProfile: goalProfile,
                userScan: baseline
            )
            let rollbacks = improver.listRollbackBatches(for: project.path)
            return (generated, rollbacks)
        }.value

        projectPlans[project.path] = plan
        projectRollbackBatches[project.path] = batches
        return plan
    }

    public func refineImprovementPlanWithAI(
        for project: DiscoveredProject,
        goalProfile: ProjectGoalProfile,
        currentPlan: HarnessImprovementPlan,
        assessor: DetectedCLIAssessor,
        customNotes: String = ""
    ) async throws -> HarnessImprovementPlan {
        isImprovingProject = true
        defer { isImprovingProject = false }

        let asvc = assessmentService
        let improver = harnessImprover
        let assessment: ProjectHarnessAssessment
        if let existing = projectAssessments[project.path] {
            assessment = existing
        } else {
            assessment = await assessProject(project)
        }
        let homeDir = scanner.homeDirectory

        let refinedPlan = try await Task.detached(priority: .userInitiated) {
            struct AIRefinementEntry: Codable {
                let relativePath: String
                let rationale: String?
                let markdownContent: String
            }
            struct AIRefinementResponse: Codable {
                let notes: [String]?
                let instructions: [AIRefinementEntry]?
            }

            let payload = Self.buildRedactedProjectAuditPayload(
                project: project,
                assessment: assessment,
                goalProfile: goalProfile,
                homeDirectory: homeDir
            )
            let proposedFiles = currentPlan.actions
                .filter { $0.targetRelativePath.hasSuffix(".md") }
                .map { "- \($0.targetRelativePath): \($0.title)" }
                .joined(separator: "\n")
            let extraNotes = customNotes.trimmingCharacters(in: .whitespacesAndNewlines)

            let prompt = """
            You are refining project AI harness instruction files (secrets have been redacted).
            Keep existing user-authored sections intact and include the project's Goal Summary, Tech Stack, Verification Commands, and Safety Constraints.
            \(extraNotes.isEmpty ? "" : "User Refinement Request: \(SecretRedactor.redactInlineSecrets(extraNotes))\n")
            Candidate markdown targets:
            \(proposedFiles.isEmpty ? "- AGENTS.md\n- CLAUDE.md" : proposedFiles)

            Return ONLY valid JSON matching:
            ```json
            {
              "notes": ["Concise note on what was refined"],
              "instructions": [
                {
                  "relativePath": "AGENTS.md",
                  "rationale": "Why this update aligns with project goals",
                  "markdownContent": "# Full updated markdown content..."
                }
              ]
            }
            ```

            PROJECT CONTEXT:
            \(payload)
            """

            let scratchDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("aienv-project-refine-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratchDir) }

            let invocation = asvc.buildInvocation(for: assessor, prompt: prompt, workingDirectory: scratchDir)
            let output = try await asvc.processExecutor(invocation, 120)
            guard output.exitCode == 0 else {
                let err = output.stderr.isEmpty ? output.stdout : output.stderr
                throw CLIAssessmentError.nonZeroExit(code: output.exitCode, message: SecretRedactor.redactInlineSecrets(err))
            }

            guard let decoded = JSONCodec.decodeFlexible(output.stdout, as: AIRefinementResponse.self),
                  let entries = decoded.instructions, !entries.isEmpty else {
                throw ConfigCodecError.parseFailed("AI CLI did not return structured instruction refinements.")
            }

            let allowedPaths: Set<String> = ["AGENTS.md", "CLAUDE.md", "GEMINI.md", ".github/copilot-instructions.md"]
            let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
            var actions = currentPlan.actions
            var notes = currentPlan.notes
            if let aiNotes = decoded.notes {
                notes.append(contentsOf: aiNotes.map { SecretRedactor.redactInlineSecrets($0) })
            }

            for entry in entries where allowedPaths.contains(entry.relativePath) {
                let targetURL = projectURL.appendingPathComponent(entry.relativePath)
                guard PathUtilities.isWithinDirectory(targetURL, root: projectURL) else { continue }
                let sym = PathUtilities.inspectSymlink(at: targetURL)
                if sym.isSymlink { continue }

                let exists = PathUtilities.entryExists(at: targetURL)
                let originalRaw = exists ? ((try? PathUtilities.safeReadString(at: targetURL)) ?? "") : ""
                let normalizedContent = entry.markdownContent.hasSuffix("\n")
                    ? entry.markdownContent
                    : entry.markdownContent + "\n"

                // Safety check: reject AI outputs containing raw secrets or <REDACTED>
                let secretFindings = SecretRedactor.detectSecretFindings(in: normalizedContent, path: entry.relativePath, format: .markdown)
                if !secretFindings.isEmpty || normalizedContent.contains(SecretRedactor.redactedPlaceholder) {
                    notes.append("Blocked AI refinement for '\(entry.relativePath)' because it contained secret-like or redacted placeholders.")
                    continue
                }

                let previewOriginal = SecretRedactor.redactInlineSecrets(originalRaw)
                let previewModified = SecretRedactor.redactInlineSecrets(normalizedContent)
                let newAction = HarnessImprovementAction(
                    title: "AI-Refined \(entry.relativePath)",
                    rationale: SecretRedactor.redactInlineSecrets(entry.rationale ?? "Refined by \(assessor.name) for project goal alignment."),
                    category: .goalAlignment,
                    targetRelativePath: entry.relativePath,
                    targetURL: targetURL,
                    operation: exists ? .updateFile : .createFile,
                    previewOriginal: previewOriginal,
                    previewModified: previewModified,
                    validationResult: .valid,
                    applyTransform: .writeInstructionMarkdown(content: normalizedContent)
                )

                if let idx = actions.firstIndex(where: { $0.targetRelativePath == entry.relativePath }) {
                    actions[idx] = newAction
                } else {
                    actions.append(newAction)
                }
            }

            let initialPlan = HarnessImprovementPlan(
                projectPath: currentPlan.projectPath,
                projectName: currentPlan.projectName,
                projectURL: currentPlan.projectURL,
                goalProfile: goalProfile,
                generatedAt: Date(),
                actions: actions,
                notes: notes
            )
            // Verify via the standard plan validation gate
            let validationErrors = improver.validatePlan(initialPlan, selectedActionIds: Set(initialPlan.actions.map(\.id)))
            if validationErrors.isEmpty {
                return initialPlan
            }

            let validatedActions = initialPlan.actions.map { action -> HarnessImprovementAction in
                guard let matchingError = validationErrors.first(where: { $0.contains(action.targetRelativePath) }) else {
                    return action
                }
                return HarnessImprovementAction(
                    id: action.id,
                    title: action.title,
                    rationale: action.rationale,
                    category: action.category,
                    targetRelativePath: action.targetRelativePath,
                    targetURL: action.targetURL,
                    operation: action.operation,
                    previewOriginal: action.previewOriginal,
                    previewModified: action.previewModified,
                    diff: action.diff,
                    validationResult: SyntaxValidationResult(isValid: false, message: matchingError),
                    applyTransform: action.applyTransform
                )
            }
            let updatedNotes = notes + validationErrors.map { "Validation warning: \($0)" }
            return HarnessImprovementPlan(
                projectPath: currentPlan.projectPath,
                projectName: currentPlan.projectName,
                projectURL: currentPlan.projectURL,
                goalProfile: goalProfile,
                generatedAt: initialPlan.generatedAt,
                actions: validatedActions,
                notes: updatedNotes
            )
        }.value

        projectPlans[project.path] = refinedPlan
        showToast("Refined improvement plan with \(assessor.name)")
        return refinedPlan
    }

    public func validateImprovementPlan(_ plan: HarnessImprovementPlan, selectedActionIds: Set<String>) -> [String] {
        harnessImprover.validatePlan(plan, selectedActionIds: selectedActionIds)
    }

    public func validateImprovementPlanAsync(_ plan: HarnessImprovementPlan, selectedActionIds: Set<String>) async -> [String] {
        let improver = harnessImprover
        return await Task.detached(priority: .userInitiated) {
            improver.validatePlan(plan, selectedActionIds: selectedActionIds)
        }.value
    }

    public func applyImprovementPlan(
        _ plan: HarnessImprovementPlan,
        selectedActionIds: Set<String>
    ) async throws -> HarnessApplyResult {
        isBusy = true
        defer { isBusy = false }

        let improver = harnessImprover
        let (result, batches) = try await Task.detached(priority: .userInitiated) {
            let applyRes = try improver.applyPlan(plan, selectedActionIds: selectedActionIds)
            let updatedBatches = improver.listRollbackBatches(for: plan.projectPath)
            return (applyRes, updatedBatches)
        }.value

        projectRollbackBatches[plan.projectPath] = batches
        await refreshAll(detectChanges: false)
        if let refreshed = projectScopeResult.projects.first(where: { $0.path == plan.projectPath }) {
            let newAssessment = await assessProject(refreshed)
            let baseline = scanResult ?? ScanResult(scannedAt: Date(), rulesetVersion: "-", tools: [], mcpServers: [], diagnostics: [])
            projectPlans[plan.projectPath] = await Task.detached(priority: .userInitiated) {
                improver.generatePlan(
                    project: refreshed,
                    assessment: newAssessment,
                    goalProfile: plan.goalProfile,
                    userScan: baseline
                )
            }.value
        }
        showToast(result.summary)
        return result
    }

    public func loadRollbackBatches(for projectPath: String) {
        let improver = harnessImprover
        Task { [weak self] in
            let batches = await Task.detached(priority: .userInitiated) {
                improver.listRollbackBatches(for: projectPath)
            }.value
            self?.projectRollbackBatches[projectPath] = batches
        }
    }

    public func rollbackProjectBatch(_ batch: HarnessRollbackBatch) async throws -> Int {
        isBusy = true
        defer { isBusy = false }

        let improver = harnessImprover
        let (count, batches) = try await Task.detached(priority: .userInitiated) {
            let rolledBack = try improver.rollback(batch)
            let updatedBatches = improver.listRollbackBatches(for: batch.projectPath)
            return (rolledBack, updatedBatches)
        }.value

        projectRollbackBatches[batch.projectPath] = batches
        await refreshAll(detectChanges: false)
        if let refreshed = projectScopeResult.projects.first(where: { $0.path == batch.projectPath }) {
            _ = await assessProject(refreshed)
        }
        showToast("Rolled back \(count) file(s) from batch '\(batch.id)'")
        return count
    }

    private nonisolated static func buildRedactedProjectAuditPayload(
        project: DiscoveredProject,
        assessment: ProjectHarnessAssessment,
        goalProfile: ProjectGoalProfile,
        homeDirectory: URL
    ) -> String {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        let agentsHubURL = homeDirectory.appendingPathComponent(".agents", isDirectory: true).standardizedFileURL
        var instructionPreviews: [ConfigValue] = []
        for item in project.instructionItems where item.format != .directory {
            let resolvedTarget = item.symlinkInfo.isSymlink ? item.resolvedURL.resolvingSymlinksInPath() : item.resolvedURL
            guard PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                || PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL) else {
                continue
            }
            if let text = try? PathUtilities.safeReadString(at: item.resolvedURL, maxBytes: 128_000) {
                let redacted = SecretRedactor.redactInlineSecrets(String(text.prefix(8_000)))
                instructionPreviews.append(.object([
                    "relativePath": .string(item.relativePath),
                    "tool": .string(item.toolName),
                    "content": .string(redacted)
                ]))
            }
        }

        let mcpSummaries: [ConfigValue] = project.mcpServers.map { mcp in
            .object([
                "name": .string(mcp.name),
                "tool": .string(mcp.toolName),
                "transport": .string(mcp.transport),
                "command": .string(SecretRedactor.redactInlineSecrets(mcp.command ?? "")),
                "envKeyNames": .array(mcp.env.keys.sorted().map(ConfigValue.string)),
                "disabled": .bool(mcp.disabled)
            ])
        }

        let findingSummaries: [ConfigValue] = assessment.findings.map { finding in
            .object([
                "severity": .string(finding.severity.rawValue),
                "category": .string(finding.category.rawValue),
                "title": .string(SecretRedactor.redactInlineSecrets(finding.title)),
                "message": .string(SecretRedactor.redactInlineSecrets(finding.message)),
                "target": .string(finding.targetRelativePath ?? "")
            ])
        }

        let root: ConfigValue = .object([
            "projectName": .string(project.name),
            "displayPath": .string(PathUtilities.contractTilde(projectURL, homeDirectory: homeDirectory)),
            "detectedTools": .array(project.detectedToolIds.map(ConfigValue.string)),
            "goalProfile": .object([
                "preset": .string(goalProfile.preset.displayName),
                "summary": .string(SecretRedactor.redactInlineSecrets(goalProfile.summary)),
                "stacks": .array(goalProfile.primaryStacks.map(ConfigValue.string)),
                "verificationCommands": .array(goalProfile.verificationCommands.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                "priorityGoals": .array(goalProfile.priorityGoals.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                "constraints": .array(goalProfile.constraints.map { .string(SecretRedactor.redactInlineSecrets($0)) })
            ]),
            "deterministicScore": .int(Int64(assessment.overallScore)),
            "healthStatus": .string(assessment.healthStatus.rawValue),
            "findings": .array(findingSummaries),
            "mcpServers": .array(mcpSummaries),
            "instructions": .array(instructionPreviews)
        ])

        return (try? JSONCodec.encodeString(root, prettyPrinted: true)) ?? "{}"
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
        return (try? PathUtilities.safeReadString(at: expanded)) ?? ""
    }

    public func applyInstructionOptimization(_ proposal: InstructionOptimizationProposal) async throws {
        if let item = findScannedItem(for: proposal), !item.isDirectory {
            try await saveEditedConfig(text: proposal.optimizedContent, for: item)
            return
        }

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
