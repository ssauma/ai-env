import Foundation

public enum DiagnosticFixAction: Sendable, Equatable {
    case removeBrokenSymlink(path: String)
    case relinkSymlink(linkPath: String, newTarget: String)
    case replaceFileContent(toolId: String, itemId: String, path: String, newContent: String)
    case syncMCPServer(serverName: String, sourceToolId: String, targetToolIds: [String])
    case disableMCPServer(serverName: String, toolId: String)
    case removeMCPServer(serverName: String, toolId: String)
    case removeStaleProjectEntry(toolId: String, projectPath: String)
}

public struct DiagnosticFixOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let description: String
    public let isDestructive: Bool
    public let action: DiagnosticFixAction
    public let previewOriginal: String?
    public let previewModified: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        description: String,
        isDestructive: Bool = false,
        action: DiagnosticFixAction,
        previewOriginal: String? = nil,
        previewModified: String? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.isDestructive = isDestructive
        self.action = action
        self.previewOriginal = previewOriginal
        self.previewModified = previewModified
    }
}

public struct DiagnosticAnalysis: Sendable, Equatable {
    public let issue: DiagnosticIssue
    public let rootCauseSummary: String
    public let evidenceLines: [String]
    public let codeSnippet: String?
    public let proposedFixes: [DiagnosticFixOption]

    public init(
        issue: DiagnosticIssue,
        rootCauseSummary: String,
        evidenceLines: [String],
        codeSnippet: String? = nil,
        proposedFixes: [DiagnosticFixOption]
    ) {
        self.issue = issue
        self.rootCauseSummary = rootCauseSummary
        self.evidenceLines = evidenceLines
        self.codeSnippet = codeSnippet
        self.proposedFixes = proposedFixes
    }
}

public struct AIDiagnosticResponse: Codable, Sendable, Equatable {
    public let rootCause: String
    public let explanation: String
    public let steps: [String]
    public let proposedFileContent: String?

    public init(
        rootCause: String,
        explanation: String,
        steps: [String] = [],
        proposedFileContent: String? = nil
    ) {
        self.rootCause = rootCause
        self.explanation = explanation
        self.steps = steps
        self.proposedFileContent = proposedFileContent
    }

    enum CodingKeys: String, CodingKey {
        case rootCause, explanation, steps, proposedFileContent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootCause = try c.decodeIfPresent(String.self, forKey: .rootCause) ?? "Analysis"
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        steps = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
        proposedFileContent = try c.decodeIfPresent(String.self, forKey: .proposedFileContent)
    }
}

public enum DiagnosticRepairError: Error, LocalizedError, Sendable {
    case notASymlink(String)
    case missingTargetItem(String)
    case missingMCPSource(String)

    public var errorDescription: String? {
        switch self {
        case let .notASymlink(path):
            return "Refusing to modify '\(path)' because it is not a symbolic link."
        case let .missingTargetItem(path):
            return "Could not locate config item for '\(path)'."
        case let .missingMCPSource(msg):
            return msg
        }
    }
}

public final class DiagnosticRepairService: Sendable {
    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    // MARK: - Deterministic Root-Cause Analysis

    public func analyze(issue: DiagnosticIssue, scan: ScanResult) -> DiagnosticAnalysis {
        switch issue.kind {
        case .brokenSymlink:
            return analyzeBrokenSymlink(issue: issue)
        case .parseError:
            return analyzeParseError(issue: issue, scan: scan)
        case .mcpDrift:
            return analyzeMCPDrift(issue: issue, scan: scan)
        case .brokenMCPCommand:
            return analyzeBrokenMCPCommand(issue: issue, scan: scan)
        case .brokenHookCommand:
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: "Hook configuration references a script or executable path that no longer exists.",
                evidenceLines: [
                    issue.detail,
                    issue.path.map { "Config file: \($0)" } ?? "Tool: \(issue.toolName)"
                ],
                proposedFixes: []
            )
        case .staleProjectEntry:
            return analyzeStaleProjectEntry(issue: issue)
        case .scopeConflict:
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [
                    issue.projectPath.map { "Project: \($0)" } ?? "Scope: \(issue.scopeLabel ?? "Project")",
                    "Project-level config overrides User-level defaults. Inspect both in Scopes & Cleanup or Compare Providers."
                ],
                proposedFixes: []
            )
        case .duplicateAssetCopy:
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [
                    issue.assetName.map { "Asset: \($0)" } ?? "Tool: \(issue.toolName)",
                    "Use Scopes & Cleanup -> Centralize & Dedup to move the canonical copy to ~/.agents/skills and link tools."
                ],
                proposedFixes: []
            )
        case .unreadable:
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: "macOS denied read permission to \(issue.path ?? issue.toolName).",
                evidenceLines: [
                    "File path: \(issue.path ?? "unknown")",
                    "Check System Settings -> Privacy & Security -> Full Disk Access or file POSIX permissions."
                ],
                proposedFixes: []
            )
        case .other:
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [issue.path.map { "Path: \($0)" } ?? "Tool: \(issue.toolName)"],
                proposedFixes: []
            )
        }
    }

    private func analyzeBrokenSymlink(issue: DiagnosticIssue) -> DiagnosticAnalysis {
        let linkPath = issue.path ?? ""
        let linkURL = PathUtilities.expandTilde(linkPath, homeDirectory: homeDirectory)
        let symInfo = PathUtilities.inspectSymlink(at: linkURL)
        let targetStr = symInfo.target ?? issue.symlinkTarget ?? "unknown"
        let linkName = linkURL.lastPathComponent

        var evidence: [String] = [
            "Symlink location: \(linkPath)",
            "Missing target: \(targetStr)"
        ]

        var fixes: [DiagnosticFixOption] = []
        let candidates = findReplacementTargets(named: linkName, excludingURL: linkURL)
        if candidates.isEmpty {
            evidence.append("No matching replacement directory/file named '\(linkName)' found in ~/.agents, ~/.claude, ~/.codex, or ~/.cursor.")
        } else {
            for candidate in candidates {
                let candidateContracted = PathUtilities.contractTilde(candidate, homeDirectory: homeDirectory)
                evidence.append("Found valid candidate: \(candidateContracted)")
                let destTarget = preferredLinkDestination(for: candidate, from: linkURL)
                fixes.append(DiagnosticFixOption(
                    title: "Relink to \(candidateContracted)",
                    description: "Point symlink '\(linkName)' to valid existing target '\(destTarget)'.",
                    isDestructive: false,
                    action: .relinkSymlink(linkPath: linkPath, newTarget: destTarget)
                ))
            }
        }

        if symInfo.isSymlink {
            fixes.append(DiagnosticFixOption(
                title: "Remove Broken Symlink",
                description: "Safely delete the dangling symbolic link at \(linkPath) (does not touch any target files).",
                isDestructive: true,
                action: .removeBrokenSymlink(path: linkPath)
            ))
        }

        return DiagnosticAnalysis(
            issue: issue,
            rootCauseSummary: "The symbolic link '\(linkName)' points to a target that no longer exists or was moved (\(targetStr)).",
            evidenceLines: evidence,
            proposedFixes: fixes
        )
    }

    private func analyzeParseError(issue: DiagnosticIssue, scan: ScanResult) -> DiagnosticAnalysis {
        guard let item = findItem(for: issue, in: scan) else {
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [issue.path ?? issue.toolName],
                proposedFixes: []
            )
        }

        let rawText = (try? String(contentsOf: item.resolvedURL, encoding: .utf8)) ?? ""
        let validation: SyntaxValidationResult
        switch item.rule.format {
        case .json:
            validation = JSONCodec.validate(rawText)
        case .toml:
            validation = TOMLCodec.validate(rawText)
        case .plist:
            validation = PlistCodec.validate(rawText)
        default:
            validation = .valid
        }

        var evidence: [String] = [
            "File: \(item.rule.path) (\(item.rule.format.rawValue.uppercased()))",
            "Parser error: \(validation.message ?? issue.detail)"
        ]
        if let line = validation.line {
            evidence.append("Reported line: \(line)")
        }

        let snippet = buildLineSnippet(from: redactInlineTokens(rawText), aroundLine: validation.line ?? 1)
        var fixes: [DiagnosticFixOption] = []

        if item.rule.format == .json, !rawText.isEmpty {
            let stripped = JSONCodec.stripJSONC(rawText)
            if let parsed = try? JSONCodec.parse(stripped, allowJSONC: false),
               let pretty = try? JSONCodec.encodeString(parsed, prettyPrinted: true) {
                evidence.append("Root cause: File contains JSONC comments (// or /* */) or trailing commas not allowed in strict JSON.")
                fixes.append(DiagnosticFixOption(
                    title: "Convert to Valid Strict JSON",
                    description: "Strip comments/trailing commas and reformat as strict JSON (pre-edit backup created automatically).",
                    isDestructive: false,
                    action: .replaceFileContent(
                        toolId: item.toolId,
                        itemId: item.rule.id,
                        path: item.rule.path,
                        newContent: pretty
                    ),
                    previewOriginal: rawText,
                    previewModified: pretty
                ))
            }
        }

        return DiagnosticAnalysis(
            issue: issue,
            rootCauseSummary: "Syntax error in \(item.rule.label): \(validation.message ?? issue.detail)",
            evidenceLines: evidence,
            codeSnippet: snippet,
            proposedFixes: fixes
        )
    }

    private func analyzeMCPDrift(issue: DiagnosticIssue, scan: ScanResult) -> DiagnosticAnalysis {
        let serverName = issue.mcpServerName ?? ""
        let entries = scan.mcpServers.filter { $0.name == serverName }
        guard !entries.isEmpty else {
            return DiagnosticAnalysis(
                issue: issue,
                rootCauseSummary: issue.detail,
                evidenceLines: [],
                proposedFixes: []
            )
        }

        var evidence: [String] = []
        let transports = Set(entries.map(\.transport))
        let commands = Set(entries.map { "\($0.command ?? "") \($0.args.joined(separator: " "))".trimmingCharacters(in: .whitespaces) })
        let urls = Set(entries.compactMap(\.url))
        let disabledStates = Set(entries.map(\.disabled))

        if transports.count > 1 { evidence.append("Differs in transport: \(transports.sorted().joined(separator: " vs "))") }
        if commands.count > 1 { evidence.append("Differs in command/args across tools.") }
        if urls.count > 1 { evidence.append("Differs in URL: \(urls.sorted().joined(separator: " vs "))") }
        if disabledStates.count > 1 { evidence.append("Differs in enabled/disabled state across tools.") }

        for entry in entries {
            let state = entry.disabled ? "disabled" : "enabled"
            let target = entry.command.map { "\($0) \(entry.args.joined(separator: " "))" } ?? entry.url ?? entry.transport
            evidence.append("• \(entry.toolName) [\(state)]: \(target)")
        }

        let writableToolsById = Dictionary(
            uniqueKeysWithValues: scan.installedTools
                .filter { $0.rule.mcpExtractors.contains(where: \.writable) }
                .map { ($0.id, $0) }
        )

        var fixes: [DiagnosticFixOption] = []
        for source in entries {
            let targetIds = entries
                .filter { $0.toolId != source.toolId && $0.comparisonSignature != source.comparisonSignature && writableToolsById[$0.toolId] != nil }
                .map(\.toolId)
            guard !targetIds.isEmpty else { continue }
            let targetNames = targetIds.compactMap { writableToolsById[$0]?.rule.name }.joined(separator: ", ")
            fixes.append(DiagnosticFixOption(
                title: "Use \(source.toolName)'s config for all",
                description: "Sync '\(serverName)' from \(source.toolName) to \(targetNames) (creates pre-edit backups).",
                isDestructive: false,
                action: .syncMCPServer(
                    serverName: serverName,
                    sourceToolId: source.toolId,
                    targetToolIds: targetIds
                )
            ))
        }

        return DiagnosticAnalysis(
            issue: issue,
            rootCauseSummary: "MCP server '\(serverName)' is configured differently across \(entries.count) tools.",
            evidenceLines: evidence,
            proposedFixes: fixes
        )
    }

    private func analyzeBrokenMCPCommand(issue: DiagnosticIssue, scan: ScanResult) -> DiagnosticAnalysis {
        let serverName = issue.mcpServerName ?? ""
        let matchingEntry = scan.mcpServers.first { $0.name == serverName && $0.toolId == issue.toolId }
        var evidence: [String] = [
            "Tool: \(issue.toolName) (\(issue.scopeLabel ?? "User") Scope)",
            issue.detail
        ]
        if let path = issue.path {
            evidence.append("Source: \(path)")
        }
        if let entry = matchingEntry {
            let cmdDisplay = [entry.command ?? ""] + entry.args
            evidence.append("Configured command: \(cmdDisplay.joined(separator: " "))")
        }

        var fixes: [DiagnosticFixOption] = []
        let isUserLevelTool = (issue.projectPath == nil)
        let isWritable = scan.tools.first(where: { $0.id == issue.toolId })?.rule.mcpExtractors.contains(where: \.writable) == true

        if isUserLevelTool && isWritable && !serverName.isEmpty {
            fixes.append(DiagnosticFixOption(
                title: "Disable MCP Server '\(serverName)'",
                description: "Keep configuration in \(issue.toolName) but mark it disabled so the client stops failing to spawn it (pre-edit backup saved).",
                isDestructive: false,
                action: .disableMCPServer(serverName: serverName, toolId: issue.toolId)
            ))
            fixes.append(DiagnosticFixOption(
                title: "Remove MCP Server '\(serverName)'",
                description: "Delete '\(serverName)' from \(issue.toolName) (pre-edit backup saved).",
                isDestructive: true,
                action: .removeMCPServer(serverName: serverName, toolId: issue.toolId)
            ))
        }

        return DiagnosticAnalysis(
            issue: issue,
            rootCauseSummary: "MCP server '\(serverName)' cannot start because its executable, referenced script, or endpoint is invalid.",
            evidenceLines: evidence,
            proposedFixes: fixes
        )
    }

    private func analyzeStaleProjectEntry(issue: DiagnosticIssue) -> DiagnosticAnalysis {
        let projPath = issue.projectPath ?? ""
        let fixes: [DiagnosticFixOption] = projPath.isEmpty ? [] : [
            DiagnosticFixOption(
                title: "Remove Stale Project Entry",
                description: "Remove '\(projPath)' from \(issue.toolName) config (pre-edit backup created automatically).",
                isDestructive: true,
                action: .removeStaleProjectEntry(toolId: issue.toolId, projectPath: projPath)
            )
        ]

        return DiagnosticAnalysis(
            issue: issue,
            rootCauseSummary: "Registered project folder '\(projPath)' no longer exists on disk.",
            evidenceLines: [
                "Config file: \(issue.path ?? issue.toolName)",
                "Missing directory: \(projPath)"
            ],
            proposedFixes: fixes
        )
    }

    // MARK: - Applying Deterministic Fixes

    @discardableResult
    public func applyFix(
        _ fix: DiagnosticFixOption,
        scan: ScanResult,
        editor: ConfigEditorService
    ) throws -> String {
        let fm = FileManager.default

        switch fix.action {
        case let .removeBrokenSymlink(path):
            let url = PathUtilities.expandTilde(path, homeDirectory: homeDirectory)
            let sym = PathUtilities.inspectSymlink(at: url)
            guard sym.isSymlink else {
                throw DiagnosticRepairError.notASymlink(path)
            }
            try fm.removeItem(at: url)
            return "Removed broken symlink at \(path)"

        case let .relinkSymlink(linkPath, newTarget):
            let url = PathUtilities.expandTilde(linkPath, homeDirectory: homeDirectory)
            let sym = PathUtilities.inspectSymlink(at: url)
            guard sym.isSymlink else {
                throw DiagnosticRepairError.notASymlink(linkPath)
            }
            try fm.removeItem(at: url)
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: newTarget)
            return "Relinked \(linkPath) -> \(newTarget)"

        case let .replaceFileContent(toolId, itemId, path, newContent):
            guard let tool = scan.tools.first(where: { $0.id == toolId }),
                  let item = tool.item(withId: itemId) ?? tool.items.first(where: { $0.rule.path == path }) else {
                throw DiagnosticRepairError.missingTargetItem(path)
            }
            try editor.save(text: newContent, to: item)
            return "Updated \(path) (pre-edit backup saved)"

        case let .syncMCPServer(serverName, sourceToolId, targetToolIds):
            guard let sourceEntry = scan.mcpServers.first(where: { $0.name == serverName && $0.toolId == sourceToolId }) else {
                throw DiagnosticRepairError.missingMCPSource("Source MCP entry '\(serverName)' in '\(sourceToolId)' not found.")
            }
            var updatedTools: [String] = []
            for targetId in targetToolIds {
                guard let targetTool = scan.tools.first(where: { $0.id == targetId }),
                      let extractor = targetTool.rule.mcpExtractors.first(where: \.writable) else {
                    continue
                }
                try editor.copyMCPServer(sourceEntry, to: targetTool, targetExtractor: extractor)
                updatedTools.append(targetTool.rule.name)
            }
            return "Synced '\(serverName)' to \(updatedTools.joined(separator: ", "))"

        case let .disableMCPServer(serverName, toolId):
            guard let tool = scan.tools.first(where: { $0.id == toolId }),
                  let extractor = tool.rule.mcpExtractors.first(where: \.writable),
                  let entry = scan.mcpServers.first(where: { $0.name == serverName && $0.toolId == toolId }) else {
                throw DiagnosticRepairError.missingMCPSource("Writable MCP '\(serverName)' in '\(toolId)' not found.")
            }
            var draft = MCPServerDraft(from: entry)
            draft.disabled = true
            try editor.upsertMCPServer(draft, into: tool, extractor: extractor)
            return "Disabled '\(serverName)' in \(tool.rule.name)"

        case let .removeMCPServer(serverName, toolId):
            guard let tool = scan.tools.first(where: { $0.id == toolId }),
                  let extractor = tool.rule.mcpExtractors.first(where: \.writable) else {
                throw DiagnosticRepairError.missingMCPSource("Writable MCP '\(serverName)' in '\(toolId)' not found.")
            }
            try editor.deleteMCPServer(named: serverName, from: tool, extractor: extractor)
            return "Removed '\(serverName)' from \(tool.rule.name)"

        case let .removeStaleProjectEntry(toolId, projectPath):
            guard let tool = scan.tools.first(where: { $0.id == toolId }) else {
                throw DiagnosticRepairError.missingTargetItem(projectPath)
            }
            try editor.removeProjectEntry(projectPath: projectPath, from: tool)
            return "Removed stale project '\(URL(fileURLWithPath: projectPath).lastPathComponent)' from \(tool.rule.name)"
        }
    }

    // MARK: - Batch Cleanup Helpers

    @discardableResult
    public func removeAllStaleProjectEntries(
        projectScan: ProjectScopeScanResult,
        userScan: ScanResult,
        editor: ConfigEditorService
    ) throws -> Int {
        var count = 0
        for staleProject in projectScan.staleProjects {
            for src in staleProject.registrationSources {
                guard let toolId = src.toolId,
                      let tool = userScan.tools.first(where: { $0.id == toolId }) else {
                    continue
                }
                try editor.removeProjectEntry(projectPath: staleProject.path, from: tool)
                count += 1
            }
        }
        return count
    }

    @discardableResult
    public func removeAllBrokenSymlinks(diagnostics: [DiagnosticIssue]) throws -> Int {
        let fm = FileManager.default
        var removed = 0
        var seen: Set<String> = []
        for issue in diagnostics where issue.kind == .brokenSymlink {
            guard let rawPath = issue.path, !seen.contains(rawPath) else { continue }
            seen.insert(rawPath)
            let url = PathUtilities.expandTilde(rawPath, homeDirectory: homeDirectory)
            let sym = PathUtilities.inspectSymlink(at: url)
            if sym.isSymlink && sym.isBroken {
                try fm.removeItem(at: url)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - AI CLI Deep Root-Cause Analysis

    public func runAIAnalysis(
        issue: DiagnosticIssue,
        analysis: DiagnosticAnalysis,
        scan: ScanResult,
        assessor: DetectedCLIAssessor,
        assessmentService: CLIAssessmentService,
        timeoutSeconds: TimeInterval = 90
    ) async throws -> AIDiagnosticResponse {
        var contextDict: [String: ConfigValue] = [
            "issueTitle": .string(issue.title),
            "issueKind": .string(issue.kind.rawValue),
            "toolId": .string(issue.toolId),
            "toolName": .string(issue.toolName),
            "detail": .string(issue.detail),
            "deterministicRootCause": .string(analysis.rootCauseSummary),
            "evidence": .array(analysis.evidenceLines.map(ConfigValue.string))
        ]
        if let path = issue.path { contextDict["path"] = .string(path) }
        if let snippet = analysis.codeSnippet { contextDict["codeSnippet"] = .string(snippet) }

        var canProposeFileContent = false
        if issue.kind == .parseError,
           let item = findItem(for: issue, in: scan),
           !item.isDirectory,
           item.rule.kind != .auth,
           let text = try? String(contentsOf: item.resolvedURL, encoding: .utf8) {
            let bounded = redactInlineTokens(String(text.prefix(16_000)))
            contextDict["fileContent"] = .string(bounded)
            contextDict["fileFormat"] = .string(item.rule.format.rawValue)
            canProposeFileContent = true
        }

        let payload = (try? JSONCodec.encodeString(.object(contextDict), prettyPrinted: true)) ?? "{}"
        let prompt = """
        You are an expert macOS developer-environment diagnostician.
        Analyze the following configuration diagnostic issue and explain the exact root cause and concrete fix steps in concise Korean.
        \(canProposeFileContent ? "If the file has a syntax error that can be fixed, include the complete corrected file text in `proposedFileContent` (otherwise null)." : "Set `proposedFileContent` to null.")

        Return ONLY a JSON object matching:
        ```json
        {
          "rootCause": "1-sentence root cause in Korean",
          "explanation": "Clear explanation in Korean",
          "steps": ["Step 1", "Step 2"],
          "proposedFileContent": null
        }
        ```

        DIAGNOSTIC CONTEXT:
        \(payload)
        """

        let scratchWorkDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aienv-diag-work-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratchWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchWorkDir) }

        let invocation = assessmentService.buildInvocation(for: assessor, prompt: prompt, workingDirectory: scratchWorkDir)
        let output = try await assessmentService.processExecutor(invocation, timeoutSeconds)
        guard output.exitCode == 0 else {
            let err = output.stderr.isEmpty ? output.stdout : output.stderr
            throw CLIAssessmentError.nonZeroExit(code: output.exitCode, message: err)
        }

        let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIAssessmentError.emptyOutput
        }

        return parseAIDiagnosticResponse(trimmed)
    }

    public func parseAIDiagnosticResponse(_ rawOutput: String) -> AIDiagnosticResponse {
        let decoder = JSONDecoder()
        if let data = rawOutput.data(using: .utf8),
           let direct = try? decoder.decode(AIDiagnosticResponse.self, from: data) {
            return direct
        }
        if let start = rawOutput.firstIndex(of: "{"),
           let end = rawOutput.lastIndex(of: "}") {
            let sub = String(rawOutput[start...end])
            if let data = sub.data(using: .utf8),
               let parsed = try? decoder.decode(AIDiagnosticResponse.self, from: data) {
                return parsed
            }
        }
        return AIDiagnosticResponse(
            rootCause: "CLI Analysis",
            explanation: rawOutput,
            steps: [],
            proposedFileContent: nil
        )
    }

    // MARK: - Helpers

    private func findItem(for issue: DiagnosticIssue, in scan: ScanResult) -> ScannedItem? {
        guard let tool = scan.tools.first(where: { $0.id == issue.toolId }) else { return nil }
        if let itemId = issue.itemId, let item = tool.item(withId: itemId) {
            return item
        }
        if let path = issue.path {
            return tool.items.first(where: { $0.rule.path == path })
        }
        return nil
    }

    private func findReplacementTargets(named name: String, excludingURL: URL) -> [URL] {
        let fm = FileManager.default
        let searchParents = [
            ".agents/skills",
            ".claude/skills",
            ".codex/skills",
            ".cursor/skills",
            ".agents/plugins"
        ]
        var results: [URL] = []
        for parent in searchParents {
            let candidate = homeDirectory.appendingPathComponent(parent).appendingPathComponent(name)
            if candidate.standardizedFileURL.path == excludingURL.standardizedFileURL.path {
                continue
            }
            let sym = PathUtilities.inspectSymlink(at: candidate)
            if sym.isSymlink && sym.isBroken {
                continue
            }
            if fm.fileExists(atPath: candidate.path) {
                results.append(candidate)
            }
        }
        return results
    }

    private func preferredLinkDestination(for candidate: URL, from linkURL: URL) -> String {
        let agentsSkillPrefix = homeDirectory.appendingPathComponent(".agents/skills").standardizedFileURL.path + "/"
        let candidatePath = candidate.standardizedFileURL.path
        let linkParent = linkURL.deletingLastPathComponent().standardizedFileURL.path
        let homeSkillsParent = homeDirectory.appendingPathComponent(".claude/skills").standardizedFileURL.path
        let codexSkillsParent = homeDirectory.appendingPathComponent(".codex/skills").standardizedFileURL.path
        let cursorSkillsParent = homeDirectory.appendingPathComponent(".cursor/skills").standardizedFileURL.path

        if candidatePath.hasPrefix(agentsSkillPrefix),
           (linkParent == homeSkillsParent || linkParent == codexSkillsParent || linkParent == cursorSkillsParent) {
            return "../../.agents/skills/\(candidate.lastPathComponent)"
        }
        return candidatePath
    }

    private func buildLineSnippet(from text: String, aroundLine targetLine: Int) -> String? {
        guard !text.isEmpty else { return nil }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let clamped = max(1, min(targetLine, lines.count))
        let start = max(1, clamped - 3)
        let end = min(lines.count, clamped + 3)
        return (start...end).map { num in
            let marker = (num == clamped) ? ">" : " "
            return String(format: "%@ %4d | %@", marker, num, lines[num - 1])
        }.joined(separator: "\n")
    }

    private func redactInlineTokens(_ text: String) -> String {
        let pattern = #"(sk-[A-Za-z0-9_\-]{12,}|gh[pous]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,}|AIza[0-9A-Za-z\-_]{16,}|xox[bp]-[A-Za-z0-9\-]{12,})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: SecretRedactor.redactedPlaceholder)
    }
}
