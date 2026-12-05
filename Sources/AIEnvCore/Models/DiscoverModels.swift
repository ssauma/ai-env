import Foundation

public enum TrendCategory: String, CaseIterable, Identifiable, Sendable {
    case mcpServers
    case agentSkills
    case aiTools
    case allHot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mcpServers: return "MCP Servers"
        case .agentSkills: return "Agent Skills"
        case .aiTools: return "AI CLIs & Tools"
        case .allHot: return "All Hot"
        }
    }

    public var searchQualifier: String {
        switch self {
        case .mcpServers:
            return "(topic:mcp-server OR \"mcp server\" in:name,description,topics)"
        case .agentSkills:
            return "(topic:agent-skills OR topic:claude-skills OR \"agent skill\" in:name,description,topics OR \"SKILL.md\" in:readme)"
        case .aiTools:
            return "(topic:ai-agent OR topic:coding-assistant OR \"claude code\" OR \"codex cli\" in:description,topics)"
        case .allHot:
            return "(topic:mcp OR topic:mcp-server OR topic:ai-agent OR topic:agent-skills OR \"model context protocol\" in:description)"
        }
    }
}

public enum TrendTimeframe: String, CaseIterable, Identifiable, Sendable {
    case week
    case month
    case risingActive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .week: return "Last 7 Days"
        case .month: return "Last 30 Days"
        case .risingActive: return "Active & Top"
        }
    }
}

public struct TrendingRepository: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: Int
    public let fullName: String
    public let name: String
    public let ownerLogin: String
    public let description: String
    public let htmlURL: String
    public let cloneURL: String
    public let stars: Int
    public let forks: Int
    public let language: String?
    public let topics: [String]
    public let licenseName: String?
    public let defaultBranch: String
    public let createdAt: String
    public let updatedAt: String
    public let openIssuesCount: Int

    public init(
        id: Int,
        fullName: String,
        name: String,
        ownerLogin: String,
        description: String,
        htmlURL: String,
        cloneURL: String,
        stars: Int,
        forks: Int,
        language: String? = nil,
        topics: [String] = [],
        licenseName: String? = nil,
        defaultBranch: String = "main",
        createdAt: String = "",
        updatedAt: String = "",
        openIssuesCount: Int = 0
    ) {
        self.id = id
        self.fullName = fullName
        self.name = name
        self.ownerLogin = ownerLogin
        self.description = description
        self.htmlURL = htmlURL
        self.cloneURL = cloneURL
        self.stars = stars
        self.forks = forks
        self.language = language
        self.topics = topics
        self.licenseName = licenseName
        self.defaultBranch = defaultBranch
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.openIssuesCount = openIssuesCount
    }
}

public enum DetectedInstallKind: Sendable, Equatable {
    case agentSkill(skillPaths: [String])
    case mcpServer(draft: MCPServerDraft, requiredEnvKeys: [String])
    case cliCommand(command: String, methodLabel: String)
    case gitCloneOnly

    public var label: String {
        switch self {
        case let .agentSkill(paths):
            return paths.count > 1 ? "Agent Skills (\(paths.count))" : "Agent Skill"
        case .mcpServer:
            return "MCP Server"
        case let .cliCommand(_, method):
            return "CLI (\(method))"
        case .gitCloneOnly:
            return "Git Repository"
        }
    }
}

public struct RepoInspectionDetail: Sendable, Equatable {
    public let repo: TrendingRepository
    public let rootFiles: [String]
    public let readmeText: String
    public let packageJSONText: String?
    public let detectedInstall: DetectedInstallKind
    public let alreadyInstalledHint: String?

    public init(
        repo: TrendingRepository,
        rootFiles: [String],
        readmeText: String,
        packageJSONText: String? = nil,
        detectedInstall: DetectedInstallKind,
        alreadyInstalledHint: String? = nil
    ) {
        self.repo = repo
        self.rootFiles = rootFiles
        self.readmeText = readmeText
        self.packageJSONText = packageJSONText
        self.detectedInstall = detectedInstall
        self.alreadyInstalledHint = alreadyInstalledHint
    }
}

public struct SuggestedMCPConfig: Codable, Sendable, Equatable {
    public let name: String
    public let transport: String
    public let command: String?
    public let args: [String]
    public let url: String?
    public let requiredEnvKeys: [String]

    public init(
        name: String,
        transport: String = "stdio",
        command: String? = nil,
        args: [String] = [],
        url: String? = nil,
        requiredEnvKeys: [String] = []
    ) {
        self.name = name
        self.transport = transport
        self.command = command
        self.args = args
        self.url = url
        self.requiredEnvKeys = requiredEnvKeys
    }

    enum CodingKeys: String, CodingKey {
        case name, transport, command, args, url, requiredEnvKeys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "mcp-server"
        transport = try c.decodeIfPresent(String.self, forKey: .transport) ?? "stdio"
        command = try c.decodeIfPresent(String.self, forKey: .command)
        args = try c.decodeIfPresent([String].self, forKey: .args) ?? []
        url = try c.decodeIfPresent(String.self, forKey: .url)
        requiredEnvKeys = try c.decodeIfPresent([String].self, forKey: .requiredEnvKeys) ?? []
    }

    public func toDraft() -> MCPServerDraft {
        var envDict: [String: String] = [:]
        for key in requiredEnvKeys where !key.isEmpty {
            envDict[key] = ""
        }
        return MCPServerDraft(
            name: name,
            transport: url != nil && !(url ?? "").isEmpty ? (transport == "stdio" ? "http" : transport) : transport,
            command: command ?? "",
            args: args,
            url: url ?? "",
            env: envDict,
            disabled: false
        )
    }
}

public struct RepoAIInvestigation: Codable, Sendable, Equatable {
    public let verdict: String
    public let summary: String
    public let securityAndTrust: String
    public let overlapWithCurrentEnv: String
    public let pros: [String]
    public let consAndRisks: [String]
    public let recommendedInstallType: String
    public let suggestedMCPConfig: SuggestedMCPConfig?
    public let suggestedInstallCommand: String?

    public init(
        verdict: String,
        summary: String,
        securityAndTrust: String,
        overlapWithCurrentEnv: String,
        pros: [String] = [],
        consAndRisks: [String] = [],
        recommendedInstallType: String = "other",
        suggestedMCPConfig: SuggestedMCPConfig? = nil,
        suggestedInstallCommand: String? = nil
    ) {
        self.verdict = verdict
        self.summary = summary
        self.securityAndTrust = securityAndTrust
        self.overlapWithCurrentEnv = overlapWithCurrentEnv
        self.pros = pros
        self.consAndRisks = consAndRisks
        self.recommendedInstallType = recommendedInstallType
        self.suggestedMCPConfig = suggestedMCPConfig
        self.suggestedInstallCommand = suggestedInstallCommand
    }

    enum CodingKeys: String, CodingKey {
        case verdict, summary, securityAndTrust, overlapWithCurrentEnv
        case pros, consAndRisks, recommendedInstallType, suggestedMCPConfig, suggestedInstallCommand
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "caution"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        securityAndTrust = try c.decodeIfPresent(String.self, forKey: .securityAndTrust) ?? ""
        overlapWithCurrentEnv = try c.decodeIfPresent(String.self, forKey: .overlapWithCurrentEnv) ?? ""
        pros = try c.decodeIfPresent([String].self, forKey: .pros) ?? []
        consAndRisks = try c.decodeIfPresent([String].self, forKey: .consAndRisks) ?? []
        recommendedInstallType = try c.decodeIfPresent(String.self, forKey: .recommendedInstallType) ?? "other"
        suggestedMCPConfig = try c.decodeIfPresent(SuggestedMCPConfig.self, forKey: .suggestedMCPConfig)
        suggestedInstallCommand = try c.decodeIfPresent(String.self, forKey: .suggestedInstallCommand)
    }

    public var verdictDisplayKorean: String {
        switch verdict.lowercased() {
        case "recommended": return "설치 추천"
        case "caution": return "주의 필요"
        case "avoid": return "비추천"
        case "already_covered": return "이미 보유/대체 가능"
        default: return verdict
        }
    }
}

public struct InstallExecutionResult: Sendable, Equatable {
    public let summary: String
    public let installedPaths: [String]
    public let commandOutput: String?

    public init(summary: String, installedPaths: [String] = [], commandOutput: String? = nil) {
        self.summary = summary
        self.installedPaths = installedPaths
        self.commandOutput = commandOutput
    }
}
