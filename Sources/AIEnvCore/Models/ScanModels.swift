import Foundation

public struct DirectoryChildEntry: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let relativePath: String
    public let resolvedURL: URL
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let symlinkInfo: SymlinkInfo

    public init(
        name: String,
        relativePath: String,
        resolvedURL: URL,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date?,
        symlinkInfo: SymlinkInfo
    ) {
        self.id = relativePath
        self.name = name
        self.relativePath = relativePath
        self.resolvedURL = resolvedURL
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.symlinkInfo = symlinkInfo
    }
}

public struct ScannedItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let toolId: String
    public let rule: ConfigItemRule
    public let resolvedURL: URL
    public let exists: Bool
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let symlinkInfo: SymlinkInfo
    public let parsedValue: ConfigValue?
    public let parseError: String?
    public let children: [DirectoryChildEntry]

    public init(
        toolId: String,
        rule: ConfigItemRule,
        resolvedURL: URL,
        exists: Bool,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date?,
        symlinkInfo: SymlinkInfo,
        parsedValue: ConfigValue?,
        parseError: String?,
        children: [DirectoryChildEntry]
    ) {
        self.id = "\(toolId)::\(rule.id)"
        self.toolId = toolId
        self.rule = rule
        self.resolvedURL = resolvedURL
        self.exists = exists
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.symlinkInfo = symlinkInfo
        self.parsedValue = parsedValue
        self.parseError = parseError
        self.children = children
    }
}

public struct ScannedTool: Identifiable, Sendable, Equatable {
    public let id: String
    public let rule: ToolRule
    public let isInstalled: Bool
    public let detectedPaths: [String]
    public let items: [ScannedItem]

    public init(
        rule: ToolRule,
        isInstalled: Bool,
        detectedPaths: [String],
        items: [ScannedItem]
    ) {
        self.id = rule.id
        self.rule = rule
        self.isInstalled = isInstalled
        self.detectedPaths = detectedPaths
        self.items = items
    }

    public var existingItemCount: Int {
        items.filter(\.exists).count
    }

    public var errorCount: Int {
        items.filter { $0.parseError != nil || $0.symlinkInfo.isBroken }.count
            + items.flatMap(\.children).filter { $0.symlinkInfo.isBroken }.count
    }

    public func item(withId itemId: String) -> ScannedItem? {
        items.first { $0.rule.id == itemId }
    }
}

public struct MCPServerEntry: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let toolId: String
    public let toolName: String
    public let sourceItemId: String
    public let sourcePath: String
    public let transport: String
    public let command: String?
    public let args: [String]
    public let url: String?
    public let env: [String: String]
    public let disabled: Bool
    public let rawConfig: ConfigValue

    public init(
        name: String,
        toolId: String,
        toolName: String,
        sourceItemId: String,
        sourcePath: String,
        transport: String,
        command: String?,
        args: [String],
        url: String?,
        env: [String: String],
        disabled: Bool,
        rawConfig: ConfigValue
    ) {
        self.id = "\(toolId)::\(sourceItemId)::\(name)"
        self.name = name
        self.toolId = toolId
        self.toolName = toolName
        self.sourceItemId = sourceItemId
        self.sourcePath = sourcePath
        self.transport = transport
        self.command = command
        self.args = args
        self.url = url
        self.env = env
        self.disabled = disabled
        self.rawConfig = rawConfig
    }

    /// Normalized comparison signature ignoring provider-specific wrapper keys.
    public var comparisonSignature: String {
        let cmd = command ?? ""
        let argStr = args.joined(separator: " ")
        let urlStr = url ?? ""
        return "\(transport)|\(cmd)|\(argStr)|\(urlStr)|disabled=\(disabled)"
    }
}

public enum DiagnosticSeverity: String, Sendable, Equatable {
    case warning
    case error
    case info
}

public enum DiagnosticKind: String, Sendable, Equatable, Hashable {
    case brokenSymlink
    case parseError
    case mcpDrift
    case brokenMCPCommand
    case brokenHookCommand
    case staleProjectEntry
    case scopeConflict
    case duplicateAssetCopy
    case unreadable
    case other

    public var displayName: String {
        switch self {
        case .brokenSymlink: return "Broken Symlink"
        case .parseError: return "Syntax / Parse Error"
        case .mcpDrift: return "MCP Drift"
        case .brokenMCPCommand: return "Broken MCP"
        case .brokenHookCommand: return "Broken Hook"
        case .staleProjectEntry: return "Stale Project"
        case .scopeConflict: return "Scope Conflict"
        case .duplicateAssetCopy: return "Duplicate Asset"
        case .unreadable: return "Permission"
        case .other: return "Diagnostic"
        }
    }
}

public struct DiagnosticIssue: Identifiable, Sendable, Equatable {
    public let id: String
    public let severity: DiagnosticSeverity
    public let kind: DiagnosticKind
    public let toolId: String
    public let toolName: String
    public let itemId: String?
    public let mcpServerName: String?
    public let symlinkTarget: String?
    public let scopeLabel: String?
    public let projectPath: String?
    public let assetName: String?
    public let title: String
    public let detail: String
    public let path: String?

    public init(
        id: String = UUID().uuidString,
        severity: DiagnosticSeverity,
        kind: DiagnosticKind = .other,
        toolId: String,
        toolName: String,
        itemId: String? = nil,
        mcpServerName: String? = nil,
        symlinkTarget: String? = nil,
        scopeLabel: String? = nil,
        projectPath: String? = nil,
        assetName: String? = nil,
        title: String,
        detail: String,
        path: String? = nil
    ) {
        self.id = id
        self.severity = severity
        self.kind = kind
        self.toolId = toolId
        self.toolName = toolName
        self.itemId = itemId
        self.mcpServerName = mcpServerName
        self.symlinkTarget = symlinkTarget
        self.scopeLabel = scopeLabel
        self.projectPath = projectPath
        self.assetName = assetName
        self.title = title
        self.detail = detail
        self.path = path
    }
}

public struct ScanResult: Sendable, Equatable {
    public let scannedAt: Date
    public let rulesetVersion: String
    public let tools: [ScannedTool]
    public let mcpServers: [MCPServerEntry]
    public let diagnostics: [DiagnosticIssue]

    public init(
        scannedAt: Date,
        rulesetVersion: String,
        tools: [ScannedTool],
        mcpServers: [MCPServerEntry],
        diagnostics: [DiagnosticIssue]
    ) {
        self.scannedAt = scannedAt
        self.rulesetVersion = rulesetVersion
        self.tools = tools
        self.mcpServers = mcpServers
        self.diagnostics = diagnostics
    }

    public var installedTools: [ScannedTool] {
        tools.filter(\.isInstalled)
    }

    public var totalSkillAndRuleEntries: Int {
        installedTools
            .flatMap(\.items)
            .filter { $0.exists && ($0.rule.kind == .skills || $0.rule.kind == .rules || $0.rule.kind == .agents || $0.rule.kind == .hooks) }
            .reduce(0) { acc, item in
                acc + (item.isDirectory ? item.children.count : 1)
            }
    }
}
