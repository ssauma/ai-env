import Foundation

public enum HarnessImprovementOperation: String, Codable, Sendable {
    case createFile
    case updateFile
    case appendLines
    case removeBrokenSymlink
}

public enum HarnessApplyTransform: Sendable, Equatable {
    case writeInstructionMarkdown(content: String)
    case appendGitIgnoreLines([String])
    case convertJSONCToStrictJSON
    case redactStructuredSecrets(replacements: [String: String]) // keyPath -> "${ENV_VAR}"
    case updateTOMLSettings(topLevel: [String: ConfigValue], tables: [String: [String: ConfigValue]])
    case updateJSONSettings(updates: [String: ConfigValue])
    case removeBrokenSymlink
    case chained([HarnessApplyTransform])
}

public struct HarnessImprovementAction: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let rationale: String
    public let category: HarnessAssessmentCategory
    public let targetRelativePath: String
    public let targetURL: URL
    public let operation: HarnessImprovementOperation
    public let previewOriginal: String
    public let previewModified: String
    public let diff: DiffResult
    public let validationResult: SyntaxValidationResult
    public let applyTransform: HarnessApplyTransform

    public init(
        id: String? = nil,
        title: String,
        rationale: String,
        category: HarnessAssessmentCategory,
        targetRelativePath: String,
        targetURL: URL,
        operation: HarnessImprovementOperation,
        previewOriginal: String,
        previewModified: String,
        diff: DiffResult? = nil,
        validationResult: SyntaxValidationResult = .valid,
        applyTransform: HarnessApplyTransform
    ) {
        self.id = id ?? "\(operation.rawValue)::\(targetRelativePath)"
        self.title = title
        self.rationale = rationale
        self.category = category
        self.targetRelativePath = targetRelativePath
        self.targetURL = targetURL
        self.operation = operation
        self.previewOriginal = previewOriginal
        self.previewModified = previewModified
        self.diff = diff ?? LineDiffEngine.diff(original: previewOriginal, modified: previewModified)
        self.validationResult = validationResult
        self.applyTransform = applyTransform
    }
}

public struct HarnessImprovementPlan: Sendable, Equatable {
    public let projectPath: String
    public let projectName: String
    public let projectURL: URL
    public let goalProfile: ProjectGoalProfile
    public let generatedAt: Date
    public let actions: [HarnessImprovementAction]
    public let notes: [String]

    public init(
        projectPath: String,
        projectName: String,
        projectURL: URL? = nil,
        goalProfile: ProjectGoalProfile,
        generatedAt: Date = Date(),
        actions: [HarnessImprovementAction],
        notes: [String] = []
    ) {
        self.projectPath = projectPath
        self.projectName = projectName
        self.projectURL = projectURL ?? URL(fileURLWithPath: projectPath, isDirectory: true)
        self.goalProfile = goalProfile
        self.generatedAt = generatedAt
        self.actions = actions
        self.notes = notes
    }

    public var isEmpty: Bool {
        actions.isEmpty
    }
}

public struct HarnessRollbackEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public let relativePath: String
    public let targetPath: String
    public let existed: Bool
    public let wasSymlink: Bool
    public let symlinkTarget: String?
    public let backupBlobName: String?

    public init(
        relativePath: String,
        targetPath: String,
        existed: Bool,
        wasSymlink: Bool = false,
        symlinkTarget: String? = nil,
        backupBlobName: String? = nil
    ) {
        self.relativePath = relativePath
        self.targetPath = targetPath
        self.existed = existed
        self.wasSymlink = wasSymlink
        self.symlinkTarget = symlinkTarget
        self.backupBlobName = backupBlobName
    }
}

public struct HarnessRollbackBatch: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let projectPath: String
    public let projectName: String
    public let createdAt: Date
    public let batchDirectoryPath: String
    public let entries: [HarnessRollbackEntry]

    public init(
        id: String,
        projectPath: String,
        projectName: String,
        createdAt: Date = Date(),
        batchDirectoryPath: String,
        entries: [HarnessRollbackEntry]
    ) {
        self.id = id
        self.projectPath = projectPath
        self.projectName = projectName
        self.createdAt = createdAt
        self.batchDirectoryPath = batchDirectoryPath
        self.entries = entries
    }
}

public struct HarnessApplyResult: Sendable, Equatable {
    public let batch: HarnessRollbackBatch
    public let appliedActionIds: [String]
    public let appliedRelativePaths: [String]
    public let summary: String

    public init(
        batch: HarnessRollbackBatch,
        appliedActionIds: [String],
        appliedRelativePaths: [String],
        summary: String
    ) {
        self.batch = batch
        self.appliedActionIds = appliedActionIds
        self.appliedRelativePaths = appliedRelativePaths
        self.summary = summary
    }
}

public enum HarnessImprovementError: Error, LocalizedError, Sendable, Equatable {
    case noActionsSelected
    case validationFailed([String])
    case symlinkEscapeBlocked(path: String)
    case missingProjectDirectory(path: String)
    case applyFailedAndRolledBack(underlyingMessage: String, rolledBackCount: Int)
    case applyFailedWithRollbackFailure(underlyingMessage: String, rollbackMessage: String)
    case rollbackFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noActionsSelected:
            return "No improvement actions were selected to apply."
        case let .validationFailed(errors):
            return "Improvement plan failed validation: " + errors.joined(separator: "; ")
        case let .symlinkEscapeBlocked(path):
            return "Blocked symlink or path outside project directory: \(path)"
        case let .missingProjectDirectory(path):
            return "Project directory does not exist: \(path)"
        case let .applyFailedAndRolledBack(underlyingMessage, rolledBackCount):
            return "Apply failed (\(underlyingMessage)); automatically rolled back \(rolledBackCount) modified item(s)."
        case let .applyFailedWithRollbackFailure(underlyingMessage, rollbackMessage):
            return "Apply failed (\(underlyingMessage)); automatic rollback also encountered an error (\(rollbackMessage))."
        case let .rollbackFailed(message):
            return "Rollback failed: \(message)"
        }
    }
}
