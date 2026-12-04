import Foundation

public enum CLIAssessorKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claudeCode
    case codex
    case antigravity
    case geminiCLI
    case ollama

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code CLI"
        case .codex: return "Codex CLI"
        case .antigravity: return "Antigravity CLI"
        case .geminiCLI: return "Gemini CLI"
        case .ollama: return "Ollama"
        }
    }

    public var provider: String {
        switch self {
        case .claudeCode: return "Anthropic"
        case .codex: return "OpenAI"
        case .antigravity, .geminiCLI: return "Google"
        case .ollama: return "Local"
        }
    }

    public var binaryNames: [String] {
        switch self {
        case .claudeCode: return ["claude"]
        case .codex: return ["codex"]
        case .antigravity: return ["agy"]
        case .geminiCLI: return ["gemini"]
        case .ollama: return ["ollama"]
        }
    }
}

public struct DetectedCLIAssessor: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let kind: CLIAssessorKind
    public let name: String
    public let provider: String
    public let executablePath: String
    public let version: String
    public let isAvailable: Bool
    public let modelHint: String?

    public init(
        kind: CLIAssessorKind,
        executablePath: String,
        version: String,
        isAvailable: Bool = true,
        modelHint: String? = nil
    ) {
        self.id = kind.rawValue
        self.kind = kind
        self.name = kind.displayName
        self.provider = kind.provider
        self.executablePath = executablePath
        self.version = version
        self.isAvailable = isAvailable
        self.modelHint = modelHint
    }
}

public enum AssessmentFocus: String, Codable, Sendable, CaseIterable, Identifiable {
    case fullSystem
    case instructionsOnly
    case securityAndDrift

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullSystem: return "Full System + Instructions"
        case .instructionsOnly: return "Optimize Instructions (CLAUDE.md / AGENTS.md / GEMINI.md)"
        case .securityAndDrift: return "Security, Permissions & Drift"
        }
    }

    public var shortDescription: String {
        switch self {
        case .fullSystem:
            return "Audits permissions, MCP drift, skills, and instruction files with optimization drafts."
        case .instructionsOnly:
            return "Deep-dives into CLAUDE.md, AGENTS.md, GEMINI.md, and rules/* to reduce bloat and contradictions."
        case .securityAndDrift:
            return "Focuses on approval/sandbox policies, secret hygiene, broken symlinks, and provider drift."
        }
    }
}

public struct InstructionDocumentInfo: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let toolId: String
    public let toolName: String
    public let itemId: String
    public let path: String
    public let lineCount: Int
    public let byteCount: Int
    public let estimatedTokens: Int
    public let headings: [String]
    public let redactedContent: String

    public init(
        toolId: String,
        toolName: String,
        itemId: String,
        path: String,
        lineCount: Int,
        byteCount: Int,
        estimatedTokens: Int,
        headings: [String],
        redactedContent: String
    ) {
        self.id = "\(toolId)::\(itemId)::\(path)"
        self.toolId = toolId
        self.toolName = toolName
        self.itemId = itemId
        self.path = path
        self.lineCount = lineCount
        self.byteCount = byteCount
        self.estimatedTokens = estimatedTokens
        self.headings = headings
        self.redactedContent = redactedContent
    }
}

public struct InstructionInventory: Codable, Sendable, Equatable {
    public let documents: [InstructionDocumentInfo]
    public let totalEstimatedTokens: Int
    public let sharedHeadingOverlap: [String]
    public let uniqueHeadingsByTool: [String: [String]]

    public init(
        documents: [InstructionDocumentInfo],
        totalEstimatedTokens: Int,
        sharedHeadingOverlap: [String],
        uniqueHeadingsByTool: [String: [String]]
    ) {
        self.documents = documents
        self.totalEstimatedTokens = totalEstimatedTokens
        self.sharedHeadingOverlap = sharedHeadingOverlap
        self.uniqueHeadingsByTool = uniqueHeadingsByTool
    }

    public static let empty = InstructionInventory(
        documents: [],
        totalEstimatedTokens: 0,
        sharedHeadingOverlap: [],
        uniqueHeadingsByTool: [:]
    )
}

public enum AssessmentSeverity: String, Codable, Sendable, CaseIterable {
    case high
    case medium
    case low
    case info
}

public struct AssessmentCategoryScore: Identifiable, Codable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let score: Int
    public let summary: String

    public init(name: String, score: Int, summary: String) {
        self.name = name
        self.score = score
        self.summary = summary
    }
}

public struct AssessmentFinding: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let severity: AssessmentSeverity
    public let category: String
    public let title: String
    public let detail: String
    public let affectedPaths: [String]
    public let recommendation: String

    public init(
        id: String = UUID().uuidString,
        severity: AssessmentSeverity,
        category: String,
        title: String,
        detail: String,
        affectedPaths: [String] = [],
        recommendation: String
    ) {
        self.id = id
        self.severity = severity
        self.category = category
        self.title = title
        self.detail = detail
        self.affectedPaths = affectedPaths
        self.recommendation = recommendation
    }

    enum CodingKeys: String, CodingKey {
        case id, severity, category, title, detail, affectedPaths, recommendation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        severity = try c.decodeIfPresent(AssessmentSeverity.self, forKey: .severity) ?? .info
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "General"
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        affectedPaths = try c.decodeIfPresent([String].self, forKey: .affectedPaths) ?? []
        recommendation = try c.decodeIfPresent(String.self, forKey: .recommendation) ?? ""
    }
}

public struct InstructionOptimizationProposal: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let toolId: String
    public let itemId: String?
    public let path: String
    public let rationale: String
    public let estimatedTokenDelta: Int?
    public let optimizedContent: String

    public init(
        id: String = UUID().uuidString,
        toolId: String,
        itemId: String? = nil,
        path: String,
        rationale: String,
        estimatedTokenDelta: Int? = nil,
        optimizedContent: String
    ) {
        self.id = id
        self.toolId = toolId
        self.itemId = itemId
        self.path = path
        self.rationale = rationale
        self.estimatedTokenDelta = estimatedTokenDelta
        self.optimizedContent = optimizedContent
    }

    enum CodingKeys: String, CodingKey {
        case id, toolId, itemId, path, rationale, estimatedTokenDelta, optimizedContent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        toolId = try c.decode(String.self, forKey: .toolId)
        itemId = try c.decodeIfPresent(String.self, forKey: .itemId)
        path = try c.decode(String.self, forKey: .path)
        rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? ""
        estimatedTokenDelta = try c.decodeIfPresent(Int.self, forKey: .estimatedTokenDelta)
        optimizedContent = try c.decode(String.self, forKey: .optimizedContent)
    }
}

public struct AssessmentActionItem: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let priority: Int
    public let title: String
    public let detail: String

    public init(id: String = UUID().uuidString, priority: Int, title: String, detail: String) {
        self.id = id
        self.priority = priority
        self.title = title
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case id, priority, title, detail
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 1
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

public struct AssessmentReport: Codable, Sendable, Equatable {
    public let overallScore: Int?
    public let summary: String
    public let categories: [AssessmentCategoryScore]
    public let findings: [AssessmentFinding]
    public let instructionOptimizations: [InstructionOptimizationProposal]
    public let actionPlan: [AssessmentActionItem]
    public let rawMarkdownFallback: String?

    public init(
        overallScore: Int?,
        summary: String,
        categories: [AssessmentCategoryScore] = [],
        findings: [AssessmentFinding] = [],
        instructionOptimizations: [InstructionOptimizationProposal] = [],
        actionPlan: [AssessmentActionItem] = [],
        rawMarkdownFallback: String? = nil
    ) {
        self.overallScore = overallScore
        self.summary = summary
        self.categories = categories
        self.findings = findings
        self.instructionOptimizations = instructionOptimizations
        self.actionPlan = actionPlan
        self.rawMarkdownFallback = rawMarkdownFallback
    }

    enum CodingKeys: String, CodingKey {
        case overallScore, summary, categories, findings, instructionOptimizations, actionPlan, rawMarkdownFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        overallScore = try c.decodeIfPresent(Int.self, forKey: .overallScore)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        categories = try c.decodeIfPresent([AssessmentCategoryScore].self, forKey: .categories) ?? []
        findings = try c.decodeIfPresent([AssessmentFinding].self, forKey: .findings) ?? []
        instructionOptimizations = try c.decodeIfPresent([InstructionOptimizationProposal].self, forKey: .instructionOptimizations) ?? []
        actionPlan = try c.decodeIfPresent([AssessmentActionItem].self, forKey: .actionPlan) ?? []
        rawMarkdownFallback = try c.decodeIfPresent(String.self, forKey: .rawMarkdownFallback)
    }
}

public struct AssessmentRun: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let createdAt: Date
    public let assessorId: String
    public let assessorName: String
    public let provider: String
    public let focus: AssessmentFocus
    public let durationSeconds: Double
    public let report: AssessmentReport
    public let errorMessage: String?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        assessorId: String,
        assessorName: String,
        provider: String,
        focus: AssessmentFocus,
        durationSeconds: Double,
        report: AssessmentReport,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.assessorId = assessorId
        self.assessorName = assessorName
        self.provider = provider
        self.focus = focus
        self.durationSeconds = durationSeconds
        self.report = report
        self.errorMessage = errorMessage
    }
}
