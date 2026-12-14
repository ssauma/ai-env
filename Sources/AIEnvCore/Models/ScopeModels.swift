import Foundation

// MARK: - Project & Scope Hierarchy Models

public enum ProjectRegistrationSource: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case claudeJSON
    case codexTOML
    case workspaceFolder
    case manual

    public var displayName: String {
        switch self {
        case .claudeJSON: return "Claude (~/.claude.json)"
        case .codexTOML: return "Codex (~/.codex/config.toml)"
        case .workspaceFolder: return "Workspace"
        case .manual: return "Manual"
        }
    }

    public var shortBadge: String {
        switch self {
        case .claudeJSON: return "Claude"
        case .codexTOML: return "Codex"
        case .workspaceFolder: return "Workspace"
        case .manual: return "Manual"
        }
    }

    public var toolId: String? {
        switch self {
        case .claudeJSON: return "claude-code"
        case .codexTOML: return "codex"
        case .workspaceFolder, .manual: return nil
        }
    }
}

public enum ProjectHarnessComponentStatus: Codable, Sendable, Equatable, Hashable {
    case valid
    case symlink(target: String)
    case brokenSymlink(target: String)
    case malformed(error: String)
    case unreadable(reason: String)

    public var isError: Bool {
        switch self {
        case .brokenSymlink, .malformed, .unreadable:
            return true
        case .valid, .symlink:
            return false
        }
    }

    public var displayLabel: String {
        switch self {
        case .valid: return "Valid"
        case let .symlink(target): return "Symlink -> \(target)"
        case let .brokenSymlink(target): return "Broken Symlink -> \(target)"
        case let .malformed(error): return "Malformed: \(error)"
        case let .unreadable(reason): return "Unreadable: \(reason)"
        }
    }
}

public struct InheritedGlobalBaseline: Codable, Sendable, Equatable {
    public let inheritedGlobalTools: [String]
    public let inheritedGlobalMCPNames: [String]
    public let inheritedGlobalSkillNames: [String]

    public init(
        inheritedGlobalTools: [String] = [],
        inheritedGlobalMCPNames: [String] = [],
        inheritedGlobalSkillNames: [String] = []
    ) {
        self.inheritedGlobalTools = inheritedGlobalTools
        self.inheritedGlobalMCPNames = inheritedGlobalMCPNames
        self.inheritedGlobalSkillNames = inheritedGlobalSkillNames
    }

    public static let empty = InheritedGlobalBaseline()
}

public enum ProjectGoalPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case autoDetected
    case macOSSwiftApp
    case typeScriptWeb
    case backendAPI
    case cliLibrary
    case pythonML
    case strictSecurity
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoDetected: return "Auto-Detected"
        case .macOSSwiftApp: return "macOS / Swift App"
        case .typeScriptWeb: return "TypeScript / Web"
        case .backendAPI: return "Backend API"
        case .cliLibrary: return "CLI / Library"
        case .pythonML: return "Python / ML"
        case .strictSecurity: return "Strict Security"
        case .custom: return "Custom"
        }
    }
}

public struct ProjectGoalProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: String { projectPath }
    public var projectPath: String
    public var preset: ProjectGoalPreset
    public var summary: String
    public var primaryStacks: [String]
    public var verificationCommands: [String]
    public var priorityGoals: [String]
    public var constraints: [String]
    public var targetTools: [String]
    public var preferSharedInstructions: Bool
    public var updatedAt: Date

    public init(
        projectPath: String,
        preset: ProjectGoalPreset = .autoDetected,
        summary: String = "",
        primaryStacks: [String] = [],
        verificationCommands: [String] = [],
        priorityGoals: [String] = [],
        constraints: [String] = [],
        targetTools: [String] = ["claude-code", "codex"],
        preferSharedInstructions: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.projectPath = projectPath
        self.preset = preset
        self.summary = summary
        self.primaryStacks = primaryStacks
        self.verificationCommands = verificationCommands
        self.priorityGoals = priorityGoals
        self.constraints = constraints
        self.targetTools = targetTools
        self.preferSharedInstructions = preferSharedInstructions
        self.updatedAt = updatedAt
    }
}

public struct ProjectRegistryData: Codable, Sendable, Equatable {
    public var registeredPaths: [String]
    public var hiddenPaths: [String]
    public var goalProfiles: [String: ProjectGoalProfile]

    public init(
        registeredPaths: [String] = [],
        hiddenPaths: [String] = [],
        goalProfiles: [String: ProjectGoalProfile] = [:]
    ) {
        self.registeredPaths = registeredPaths
        self.hiddenPaths = hiddenPaths
        self.goalProfiles = goalProfiles
    }

    enum CodingKeys: String, CodingKey {
        case registeredPaths, hiddenPaths, goalProfiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        registeredPaths = try c.decodeIfPresent([String].self, forKey: .registeredPaths) ?? []
        hiddenPaths = try c.decodeIfPresent([String].self, forKey: .hiddenPaths) ?? []
        goalProfiles = try c.decodeIfPresent([String: ProjectGoalProfile].self, forKey: .goalProfiles) ?? [:]
    }

    public static let empty = ProjectRegistryData()
}

public struct ProjectConfigItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let projectPath: String
    public let relativePath: String
    public let resolvedURL: URL
    public let toolId: String
    public let toolName: String
    public let kind: ConfigItemKind
    public let format: ConfigFormat
    public let allowJSONC: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let symlinkInfo: SymlinkInfo
    public let parseError: String?
    public let parsedValue: ConfigValue?
    public let childCount: Int

    public init(
        projectPath: String,
        relativePath: String,
        resolvedURL: URL,
        toolId: String,
        toolName: String,
        kind: ConfigItemKind,
        format: ConfigFormat,
        allowJSONC: Bool = false,
        size: Int64,
        modifiedAt: Date?,
        symlinkInfo: SymlinkInfo,
        parseError: String?,
        parsedValue: ConfigValue?,
        childCount: Int = 0
    ) {
        self.id = "\(projectPath)::\(relativePath)"
        self.projectPath = projectPath
        self.relativePath = relativePath
        self.resolvedURL = resolvedURL
        self.toolId = toolId
        self.toolName = toolName
        self.kind = kind
        self.format = format
        self.allowJSONC = allowJSONC
        self.size = size
        self.modifiedAt = modifiedAt
        self.symlinkInfo = symlinkInfo
        self.parseError = parseError
        self.parsedValue = parsedValue
        self.childCount = childCount
    }

    public var componentStatus: ProjectHarnessComponentStatus {
        if symlinkInfo.isSymlink && symlinkInfo.isBroken {
            return .brokenSymlink(target: symlinkInfo.target ?? "unknown")
        }
        if let parseError, !parseError.isEmpty {
            let lower = parseError.lowercased()
            if lower.contains("not readable") || lower.contains("exceeds maximum") || lower.contains("permission") {
                return .unreadable(reason: parseError)
            }
            return .malformed(error: parseError)
        }
        if symlinkInfo.isSymlink {
            return .symlink(target: symlinkInfo.target ?? "")
        }
        return .valid
    }

    public func toScannedItem() -> ScannedItem {
        let rule = ConfigItemRule(
            id: "project::\(relativePath)",
            label: "\(URL(fileURLWithPath: projectPath).lastPathComponent) / \(relativePath)",
            path: resolvedURL.path,
            kind: kind,
            format: format,
            allowJSONC: allowJSONC
        )
        return ScannedItem(
            toolId: toolId,
            rule: rule,
            resolvedURL: resolvedURL,
            exists: FileManager.default.fileExists(atPath: resolvedURL.path),
            isDirectory: format == .directory,
            size: size,
            modifiedAt: modifiedAt,
            symlinkInfo: symlinkInfo,
            parsedValue: parsedValue,
            parseError: parseError,
            children: []
        )
    }
}

public struct ScopeOverrideEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let category: String
    public let toolId: String
    public let toolName: String
    public let keyName: String
    public let userValue: String?
    public let projectValue: String
    public let projectPath: String
    public let projectName: String
    public let isConflict: Bool

    public init(
        id: String? = nil,
        category: String,
        toolId: String,
        toolName: String,
        keyName: String,
        userValue: String?,
        projectValue: String,
        projectPath: String,
        projectName: String,
        isConflict: Bool
    ) {
        self.id = id ?? "\(projectPath)::\(toolId)::\(category)::\(keyName)"
        self.category = category
        self.toolId = toolId
        self.toolName = toolName
        self.keyName = keyName
        self.userValue = userValue
        self.projectValue = projectValue
        self.projectPath = projectPath
        self.projectName = projectName
        self.isConflict = isConflict
    }
}

public struct DiscoveredProject: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String
    public let displayPath: String
    public let directoryExists: Bool
    public let registrationSources: [ProjectRegistrationSource]
    public let items: [ProjectConfigItem]
    public let mcpServers: [MCPServerEntry]
    public let overridesUserSettings: [ScopeOverrideEntry]
    public let diagnostics: [DiagnosticIssue]
    public let inheritedBaseline: InheritedGlobalBaseline

    public init(
        name: String,
        path: String,
        displayPath: String,
        directoryExists: Bool,
        registrationSources: [ProjectRegistrationSource],
        items: [ProjectConfigItem],
        mcpServers: [MCPServerEntry],
        overridesUserSettings: [ScopeOverrideEntry],
        diagnostics: [DiagnosticIssue],
        inheritedBaseline: InheritedGlobalBaseline = .empty
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.displayPath = displayPath
        self.directoryExists = directoryExists
        self.registrationSources = registrationSources
        self.items = items
        self.mcpServers = mcpServers
        self.overridesUserSettings = overridesUserSettings
        self.diagnostics = diagnostics
        self.inheritedBaseline = inheritedBaseline
    }

    public var hasConflictsOrErrors: Bool {
        !diagnostics.isEmpty || overridesUserSettings.contains(where: \.isConflict) || !directoryExists
    }

    public var isHarnessEmpty: Bool {
        items.isEmpty && mcpServers.isEmpty
    }

    public var detectedToolIds: [String] {
        var ids = Set(items.map(\.toolId))
        ids.formUnion(mcpServers.map(\.toolId))
        for src in registrationSources {
            if let toolId = src.toolId {
                ids.insert(toolId)
            }
        }
        return ids.sorted()
    }

    public var instructionItems: [ProjectConfigItem] {
        items.filter { $0.kind == .rules }
    }

    public var skillAndPromptItems: [ProjectConfigItem] {
        items.filter { $0.kind == .skills || $0.kind == .prompts || $0.kind == .agents }
    }

    public var hookAndSettingsItems: [ProjectConfigItem] {
        items.filter { $0.kind == .hooks || $0.kind == .settings || $0.kind == .mcp }
    }
}

public struct ProjectScopeScanResult: Sendable, Equatable {
    public let scannedAt: Date
    public let workspaceRoots: [String]
    public let projects: [DiscoveredProject]
    public let diagnostics: [DiagnosticIssue]

    public init(
        scannedAt: Date = Date(),
        workspaceRoots: [String] = [],
        projects: [DiscoveredProject] = [],
        diagnostics: [DiagnosticIssue] = []
    ) {
        self.scannedAt = scannedAt
        self.workspaceRoots = workspaceRoots
        self.projects = projects
        self.diagnostics = diagnostics
    }

    public var activeProjects: [DiscoveredProject] {
        projects.filter(\.directoryExists)
    }

    public var staleProjects: [DiscoveredProject] {
        projects.filter { !$0.directoryExists }
    }

    public var totalProjectItems: Int {
        projects.reduce(0) { $0 + $1.items.count }
    }

    public var totalProjectMCPs: Int {
        projects.reduce(0) { $0 + $1.mcpServers.count }
    }

    public var overrideCount: Int {
        projects.reduce(0) { $0 + $1.overridesUserSettings.count }
    }

    public var conflictCount: Int {
        projects.reduce(0) { $0 + $1.overridesUserSettings.filter(\.isConflict).count }
    }

    public static let empty = ProjectScopeScanResult()
}

// MARK: - Asset Centralization & Deduplication Models

public struct AssetLocationEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let toolId: String
    public let toolName: String
    public let itemId: String
    public let directoryURL: URL
    public let entryURL: URL
    public let state: AssetCellState
    public let contentHash: String?
    public let modifiedAt: Date?
    public let sizeBytes: Int64

    public init(
        toolId: String,
        toolName: String,
        itemId: String,
        directoryURL: URL,
        entryURL: URL,
        state: AssetCellState,
        contentHash: String? = nil,
        modifiedAt: Date? = nil,
        sizeBytes: Int64 = 0
    ) {
        self.id = "\(toolId)::\(entryURL.path)"
        self.toolId = toolId
        self.toolName = toolName
        self.itemId = itemId
        self.directoryURL = directoryURL
        self.entryURL = entryURL
        self.state = state
        self.contentHash = contentHash
        self.modifiedAt = modifiedAt
        self.sizeBytes = sizeBytes
    }

    public var isLocalCopy: Bool {
        if case .localCopy = state { return true }
        return false
    }

    public var isSymlink: Bool {
        if case .linked = state { return true }
        return false
    }

    public var isBrokenSymlink: Bool {
        if case .brokenLink = state { return true }
        return false
    }
}

public enum AssetCentralizationStatus: String, Sendable, Equatable, Hashable, CaseIterable {
    case identicalDuplicates
    case divergedDuplicates
    case hasBrokenLinks
    case singleLocalCopy
    case partialSymlinkCoverage
    case centralized

    public var displayName: String {
        switch self {
        case .identicalDuplicates: return "Identical Dupes"
        case .divergedDuplicates: return "Diverged Dupes"
        case .hasBrokenLinks: return "Broken Symlink"
        case .singleLocalCopy: return "Local Only"
        case .partialSymlinkCoverage: return "Partial Links"
        case .centralized: return "Centralized"
        }
    }

    public var needsCleanup: Bool {
        switch self {
        case .identicalDuplicates, .divergedDuplicates, .hasBrokenLinks, .singleLocalCopy:
            return true
        case .partialSymlinkCoverage, .centralized:
            return false
        }
    }
}

public struct CentralizationCandidate: Identifiable, Sendable, Equatable {
    public let id: String
    public let assetName: String
    public let kind: ConfigItemKind
    public let status: AssetCentralizationStatus
    public let locations: [AssetLocationEntry]
    public let canonicalHubURL: URL
    public let hubHasCopy: Bool
    public let missingToolIds: [String]
    public let recommendedSourceToolId: String?

    public init(
        assetName: String,
        kind: ConfigItemKind,
        status: AssetCentralizationStatus,
        locations: [AssetLocationEntry],
        canonicalHubURL: URL,
        hubHasCopy: Bool,
        missingToolIds: [String],
        recommendedSourceToolId: String?
    ) {
        self.id = "\(kind.rawValue)::\(assetName)"
        self.assetName = assetName
        self.kind = kind
        self.status = status
        self.locations = locations
        self.canonicalHubURL = canonicalHubURL
        self.hubHasCopy = hubHasCopy
        self.missingToolIds = missingToolIds
        self.recommendedSourceToolId = recommendedSourceToolId
    }

    public var localCopyLocations: [AssetLocationEntry] {
        locations.filter(\.isLocalCopy)
    }

    public var linkedLocations: [AssetLocationEntry] {
        locations.filter(\.isSymlink)
    }

    public var brokenLocations: [AssetLocationEntry] {
        locations.filter(\.isBrokenSymlink)
    }
}

public struct CentralizationReport: Sendable, Equatable {
    public let candidates: [CentralizationCandidate]
    public let skillCapableTools: [ComparisonToolColumn]

    public init(
        candidates: [CentralizationCandidate] = [],
        skillCapableTools: [ComparisonToolColumn] = []
    ) {
        self.candidates = candidates
        self.skillCapableTools = skillCapableTools
    }

    public var identicalDuplicateCount: Int {
        candidates.filter { $0.status == .identicalDuplicates }.count
    }

    public var divergedDuplicateCount: Int {
        candidates.filter { $0.status == .divergedDuplicates }.count
    }

    public var singleLocalCount: Int {
        candidates.filter { $0.status == .singleLocalCopy }.count
    }

    public var partialCoverageCount: Int {
        candidates.filter { $0.status == .partialSymlinkCoverage }.count
    }

    public var centralizedCount: Int {
        candidates.filter { $0.status == .centralized }.count
    }

    public var brokenCount: Int {
        candidates.filter { $0.status == .hasBrokenLinks }.count
    }

    public func candidate(named name: String) -> CentralizationCandidate? {
        candidates.first { $0.assetName == name }
    }

    public static let empty = CentralizationReport()
}

public struct CentralizationActionResult: Sendable, Equatable {
    public let assetName: String
    public let hubPath: String
    public let replacedCopiesCount: Int
    public let createdLinksCount: Int
    public let backupDirectory: String?

    public init(
        assetName: String,
        hubPath: String,
        replacedCopiesCount: Int,
        createdLinksCount: Int,
        backupDirectory: String?
    ) {
        self.assetName = assetName
        self.hubPath = hubPath
        self.replacedCopiesCount = replacedCopiesCount
        self.createdLinksCount = createdLinksCount
        self.backupDirectory = backupDirectory
    }
}

public struct BatchCentralizationResult: Sendable, Equatable {
    public let processedCount: Int
    public let replacedCopiesCount: Int
    public let createdLinksCount: Int
    public let backupDirectory: String?

    public init(
        processedCount: Int,
        replacedCopiesCount: Int,
        createdLinksCount: Int,
        backupDirectory: String?
    ) {
        self.processedCount = processedCount
        self.replacedCopiesCount = replacedCopiesCount
        self.createdLinksCount = createdLinksCount
        self.backupDirectory = backupDirectory
    }
}
