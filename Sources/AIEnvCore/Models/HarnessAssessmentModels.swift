import Foundation

public enum HarnessAssessmentSeverity: String, Codable, Sendable, Comparable, CaseIterable {
    case critical
    case warning
    case info

    private var sortRank: Int {
        switch self {
        case .critical: return 0
        case .warning: return 1
        case .info: return 2
        }
    }

    public static func < (lhs: HarnessAssessmentSeverity, rhs: HarnessAssessmentSeverity) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    public var displayName: String {
        switch self {
        case .critical: return "Critical"
        case .warning: return "Warning"
        case .info: return "Info"
        }
    }

    public var penaltyPoints: Int {
        switch self {
        case .critical: return 35
        case .warning: return 15
        case .info: return 5
        }
    }
}

public enum HarnessAssessmentCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case integrity
    case security
    case mcpAndHooks
    case instructions
    case coverage
    case goalAlignment

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .integrity: return "Integrity"
        case .security: return "Security"
        case .mcpAndHooks: return "MCP & Hooks"
        case .instructions: return "Instructions"
        case .coverage: return "Tool Coverage"
        case .goalAlignment: return "Goal Alignment"
        }
    }

    public var weight: Double {
        switch self {
        case .integrity: return 0.25
        case .security: return 0.25
        case .mcpAndHooks: return 0.15
        case .instructions: return 0.15
        case .coverage: return 0.10
        case .goalAlignment: return 0.10
        }
    }
}

public enum HarnessHealthStatus: String, Codable, Sendable {
    case healthy
    case needsAttention
    case critical
    case empty

    public var displayName: String {
        switch self {
        case .healthy: return "Healthy"
        case .needsAttention: return "Needs Attention"
        case .critical: return "Critical"
        case .empty: return "Empty"
        }
    }
}

public enum HarnessAutoFixKind: Codable, Sendable, Equatable {
    case removeBrokenSymlink(path: String)
    case convertJSONCToStrictJSON(path: String)
    case removeStaleProjectEntry(toolId: String, projectPath: String)
    case openGoalImprovement
}

public struct HarnessFinding: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let severity: HarnessAssessmentSeverity
    public let category: HarnessAssessmentCategory
    public let title: String
    public let message: String
    public let targetRelativePath: String?
    public let remediation: String
    public let autoFixKind: HarnessAutoFixKind?

    public init(
        id: String? = nil,
        severity: HarnessAssessmentSeverity,
        category: HarnessAssessmentCategory,
        title: String,
        message: String,
        targetRelativePath: String? = nil,
        remediation: String,
        autoFixKind: HarnessAutoFixKind? = nil
    ) {
        self.id = id ?? "\(category.rawValue)::\(severity.rawValue)::\(targetRelativePath ?? "project")::\(title)"
        self.severity = severity
        self.category = category
        self.title = title
        self.message = message
        self.targetRelativePath = targetRelativePath
        self.remediation = remediation
        self.autoFixKind = autoFixKind
    }
}

public struct HarnessCategoryScore: Identifiable, Codable, Sendable, Equatable {
    public var id: String { category.rawValue }
    public let category: HarnessAssessmentCategory
    public let score: Int
    public let weight: Double
    public let findingCount: Int
    public let summary: String

    public init(
        category: HarnessAssessmentCategory,
        score: Int,
        weight: Double? = nil,
        findingCount: Int,
        summary: String
    ) {
        self.category = category
        self.score = max(0, min(100, score))
        self.weight = weight ?? category.weight
        self.findingCount = findingCount
        self.summary = summary
    }
}

public struct ProjectHarnessAssessment: Codable, Sendable, Equatable {
    public let projectPath: String
    public let projectName: String
    public let assessedAt: Date
    public let healthStatus: HarnessHealthStatus
    public let overallScore: Int
    public let categoryScores: [HarnessCategoryScore]
    public let findings: [HarnessFinding]
    public let summary: String
    public var aiSupplement: AssessmentRun?

    public init(
        projectPath: String,
        projectName: String,
        assessedAt: Date = Date(),
        healthStatus: HarnessHealthStatus,
        overallScore: Int,
        categoryScores: [HarnessCategoryScore],
        findings: [HarnessFinding],
        summary: String,
        aiSupplement: AssessmentRun? = nil
    ) {
        self.projectPath = projectPath
        self.projectName = projectName
        self.assessedAt = assessedAt
        self.healthStatus = healthStatus
        self.overallScore = max(0, min(100, overallScore))
        self.categoryScores = categoryScores
        self.findings = findings
        self.summary = summary
        self.aiSupplement = aiSupplement
    }

    public var criticalCount: Int {
        findings.filter { $0.severity == .critical }.count
    }

    public var warningCount: Int {
        findings.filter { $0.severity == .warning }.count
    }

    public var infoCount: Int {
        findings.filter { $0.severity == .info }.count
    }
}
