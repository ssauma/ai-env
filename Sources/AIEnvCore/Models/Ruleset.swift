import Foundation

public struct SemVer: Comparable, Sendable, Codable, Hashable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty && parts.count <= 3 else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public enum ToolCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case cliAgent
    case ide
    case desktop
    case shared
    case localModel

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cliAgent: return "CLI & Agent"
        case .ide: return "IDE & Editor"
        case .desktop: return "Desktop App"
        case .shared: return "Shared Assets"
        case .localModel: return "Local Model"
        }
    }
}

public enum ConfigItemKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case settings
    case mcp
    case rules
    case skills
    case agents
    case hooks
    case plugins
    case prompts
    case preferences
    case auth

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .settings: return "Settings"
        case .mcp: return "MCP"
        case .rules: return "Rules"
        case .skills: return "Skills"
        case .agents: return "Agents"
        case .hooks: return "Hooks"
        case .plugins: return "Plugins"
        case .prompts: return "Prompts"
        case .preferences: return "Preferences"
        case .auth: return "Auth"
        }
    }
}

public enum ConfigFormat: String, Codable, Sendable, CaseIterable {
    case json
    case toml
    case yaml
    case markdown
    case plist
    case text
    case directory

    public var isStructuredText: Bool {
        switch self {
        case .json, .toml, .plist: return true
        default: return false
        }
    }
}

public struct ConfigItemRule: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let path: String
    public let kind: ConfigItemKind
    public let format: ConfigFormat
    public let allowJSONC: Bool
    public let excludePatterns: [String]
    public let volatileKeys: [String]
    public let plistDomain: String?
    public let backupByDefault: Bool

    public init(
        id: String,
        label: String,
        path: String,
        kind: ConfigItemKind,
        format: ConfigFormat,
        allowJSONC: Bool = false,
        excludePatterns: [String] = [],
        volatileKeys: [String] = [],
        plistDomain: String? = nil,
        backupByDefault: Bool = true
    ) {
        self.id = id
        self.label = label
        self.path = path
        self.kind = kind
        self.format = format
        self.allowJSONC = allowJSONC
        self.excludePatterns = excludePatterns
        self.volatileKeys = volatileKeys
        self.plistDomain = plistDomain
        self.backupByDefault = backupByDefault
    }

    enum CodingKeys: String, CodingKey {
        case id, label, path, kind, format, allowJSONC, excludePatterns, volatileKeys, plistDomain, backupByDefault
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        path = try c.decode(String.self, forKey: .path)
        kind = try c.decode(ConfigItemKind.self, forKey: .kind)
        format = try c.decode(ConfigFormat.self, forKey: .format)
        allowJSONC = try c.decodeIfPresent(Bool.self, forKey: .allowJSONC) ?? false
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? []
        volatileKeys = try c.decodeIfPresent([String].self, forKey: .volatileKeys) ?? []
        plistDomain = try c.decodeIfPresent(String.self, forKey: .plistDomain)
        backupByDefault = try c.decodeIfPresent(Bool.self, forKey: .backupByDefault) ?? true
    }
}

public struct MCPExtractorRule: Codable, Sendable, Equatable, Hashable {
    public let itemId: String
    public let format: ConfigFormat
    public let keyPath: String
    public let writable: Bool

    public init(itemId: String, format: ConfigFormat, keyPath: String, writable: Bool = true) {
        self.itemId = itemId
        self.format = format
        self.keyPath = keyPath
        self.writable = writable
    }

    enum CodingKeys: String, CodingKey {
        case itemId, format, keyPath, writable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decode(String.self, forKey: .itemId)
        format = try c.decode(ConfigFormat.self, forKey: .format)
        keyPath = try c.decode(String.self, forKey: .keyPath)
        writable = try c.decodeIfPresent(Bool.self, forKey: .writable) ?? true
    }
}

public enum SummaryField: String, Codable, Sendable, CaseIterable {
    case model
    case reasoningEffort
    case approvalPolicy
    case sandboxMode
    case theme
    case language
    case autoUpdate
    case custom

    public var displayName: String {
        switch self {
        case .model: return "Model"
        case .reasoningEffort: return "Reasoning / Effort"
        case .approvalPolicy: return "Approval Policy"
        case .sandboxMode: return "Sandbox Mode"
        case .theme: return "Theme"
        case .language: return "Language"
        case .autoUpdate: return "Auto Update"
        case .custom: return "Custom"
        }
    }
}

public struct SummaryExtractorRule: Codable, Sendable, Equatable, Hashable {
    public let field: SummaryField
    public let customLabel: String?
    public let itemId: String
    public let keyPath: String

    public init(field: SummaryField, customLabel: String? = nil, itemId: String, keyPath: String) {
        self.field = field
        self.customLabel = customLabel
        self.itemId = itemId
        self.keyPath = keyPath
    }
}

public struct SecretRules: Codable, Sendable, Equatable, Hashable {
    public let sensitiveKeyPatterns: [String]
    public let sensitiveFileKinds: [ConfigItemKind]

    public init(
        sensitiveKeyPatterns: [String] = [],
        sensitiveFileKinds: [ConfigItemKind] = [.auth]
    ) {
        self.sensitiveKeyPatterns = sensitiveKeyPatterns
        self.sensitiveFileKinds = sensitiveFileKinds
    }

    enum CodingKeys: String, CodingKey {
        case sensitiveKeyPatterns, sensitiveFileKinds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sensitiveKeyPatterns = try c.decodeIfPresent([String].self, forKey: .sensitiveKeyPatterns) ?? []
        sensitiveFileKinds = try c.decodeIfPresent([ConfigItemKind].self, forKey: .sensitiveFileKinds) ?? [.auth]
    }

    public static let `default` = SecretRules()
}

public struct ToolRule: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let provider: String
    public let category: ToolCategory
    public let symbolName: String
    public let detectPaths: [String]
    public let items: [ConfigItemRule]
    public let mcpExtractors: [MCPExtractorRule]
    public let summaryExtractors: [SummaryExtractorRule]
    public let secretRules: SecretRules
    public let notes: String?
    public let enabled: Bool

    public init(
        id: String,
        name: String,
        provider: String,
        category: ToolCategory,
        symbolName: String = "cpu",
        detectPaths: [String],
        items: [ConfigItemRule],
        mcpExtractors: [MCPExtractorRule] = [],
        summaryExtractors: [SummaryExtractorRule] = [],
        secretRules: SecretRules = .default,
        notes: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.category = category
        self.symbolName = symbolName
        self.detectPaths = detectPaths
        self.items = items
        self.mcpExtractors = mcpExtractors
        self.summaryExtractors = summaryExtractors
        self.secretRules = secretRules
        self.notes = notes
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case id, name, provider, category, symbolName, detectPaths, items
        case mcpExtractors, summaryExtractors, secretRules, notes, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(String.self, forKey: .provider)
        category = try c.decode(ToolCategory.self, forKey: .category)
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "cpu"
        detectPaths = try c.decode([String].self, forKey: .detectPaths)
        items = try c.decode([ConfigItemRule].self, forKey: .items)
        mcpExtractors = try c.decodeIfPresent([MCPExtractorRule].self, forKey: .mcpExtractors) ?? []
        summaryExtractors = try c.decodeIfPresent([SummaryExtractorRule].self, forKey: .summaryExtractors) ?? []
        secretRules = try c.decodeIfPresent(SecretRules.self, forKey: .secretRules) ?? .default
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public struct Ruleset: Codable, Sendable, Equatable {
    public static let supportedSchemaVersion = 1

    public let schemaVersion: Int
    public let rulesetVersion: String
    public let updatedAt: String
    public let sourceURL: String?
    public let description: String?
    public let tools: [ToolRule]

    public init(
        schemaVersion: Int = Ruleset.supportedSchemaVersion,
        rulesetVersion: String,
        updatedAt: String,
        sourceURL: String? = nil,
        description: String? = nil,
        tools: [ToolRule]
    ) {
        self.schemaVersion = schemaVersion
        self.rulesetVersion = rulesetVersion
        self.updatedAt = updatedAt
        self.sourceURL = sourceURL
        self.description = description
        self.tools = tools
    }
}

public struct UserRulesetOverrides: Codable, Sendable, Equatable {
    public var disabledToolIds: [String]
    public var customTools: [ToolRule]
    public var extraItemsByToolId: [String: [ConfigItemRule]]

    public init(
        disabledToolIds: [String] = [],
        customTools: [ToolRule] = [],
        extraItemsByToolId: [String: [ConfigItemRule]] = [:]
    ) {
        self.disabledToolIds = disabledToolIds
        self.customTools = customTools
        self.extraItemsByToolId = extraItemsByToolId
    }

    public static let empty = UserRulesetOverrides()
}

public struct EffectiveRuleset: Sendable, Equatable {
    public let tools: [ToolRule]
    public let activeVersion: String
    public let bundledVersion: String
    public let sourceDescription: String
    public let overrideCount: Int
    public let isPinned: Bool
    public let updatedAt: String

    public init(
        tools: [ToolRule],
        activeVersion: String,
        bundledVersion: String,
        sourceDescription: String,
        overrideCount: Int,
        isPinned: Bool,
        updatedAt: String
    ) {
        self.tools = tools
        self.activeVersion = activeVersion
        self.bundledVersion = bundledVersion
        self.sourceDescription = sourceDescription
        self.overrideCount = overrideCount
        self.isPinned = isPinned
        self.updatedAt = updatedAt
    }
}

public struct RulesetDiffSummary: Sendable, Equatable {
    public let currentVersion: String
    public let incomingVersion: String
    public let addedTools: [String]
    public let removedTools: [String]
    public let updatedTools: [String]
    public let isUpgrade: Bool

    public init(
        currentVersion: String,
        incomingVersion: String,
        addedTools: [String],
        removedTools: [String],
        updatedTools: [String],
        isUpgrade: Bool
    ) {
        self.currentVersion = currentVersion
        self.incomingVersion = incomingVersion
        self.addedTools = addedTools
        self.removedTools = removedTools
        self.updatedTools = updatedTools
        self.isUpgrade = isUpgrade
    }
}

public struct RulesetHistoryEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let version: String
    public let installedAt: Date
    public let sourceURL: String?
    public let fileName: String

    public init(id: String, version: String, installedAt: Date, sourceURL: String?, fileName: String) {
        self.id = id
        self.version = version
        self.installedAt = installedAt
        self.sourceURL = sourceURL
        self.fileName = fileName
    }
}
