import Foundation

public final class ProjectScopeScanner: Sendable {
    public let homeDirectory: URL

    private struct MarkerSpec: Sendable {
        let relativePath: String
        let toolId: String
        let toolName: String
        let kind: ConfigItemKind
        let format: ConfigFormat
        let allowJSONC: Bool
        let mcpKeyPath: String?

        init(
            _ relativePath: String,
            toolId: String,
            toolName: String,
            kind: ConfigItemKind,
            format: ConfigFormat,
            allowJSONC: Bool = false,
            mcpKeyPath: String? = nil
        ) {
            self.relativePath = relativePath
            self.toolId = toolId
            self.toolName = toolName
            self.kind = kind
            self.format = format
            self.allowJSONC = allowJSONC
            self.mcpKeyPath = mcpKeyPath
        }
    }

    private static let projectMarkers: [MarkerSpec] = [
        MarkerSpec("CLAUDE.md", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .markdown),
        MarkerSpec("CLAUDE.local.md", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .markdown),
        MarkerSpec(".mcp.json", toolId: "claude-code", toolName: "Claude Code", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".claude/settings.json", toolId: "claude-code", toolName: "Claude Code", kind: .settings, format: .json),
        MarkerSpec(".claude/settings.local.json", toolId: "claude-code", toolName: "Claude Code", kind: .settings, format: .json),
        MarkerSpec(".claude/rules", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .directory),
        MarkerSpec(".claude/skills", toolId: "claude-code", toolName: "Claude Code", kind: .skills, format: .directory),
        MarkerSpec(".claude/commands", toolId: "claude-code", toolName: "Claude Code", kind: .prompts, format: .directory),
        MarkerSpec("AGENTS.md", toolId: "codex", toolName: "Codex", kind: .rules, format: .markdown),
        MarkerSpec(".codex/config.toml", toolId: "codex", toolName: "Codex", kind: .settings, format: .toml, mcpKeyPath: "mcp_servers"),
        MarkerSpec(".codex/skills", toolId: "codex", toolName: "Codex", kind: .skills, format: .directory),
        MarkerSpec("GEMINI.md", toolId: "gemini-cli", toolName: "Gemini CLI", kind: .rules, format: .markdown),
        MarkerSpec(".gemini/settings.json", toolId: "gemini-cli", toolName: "Gemini CLI", kind: .settings, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".cursor/mcp.json", toolId: "cursor", toolName: "Cursor", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".cursor/rules", toolId: "cursor", toolName: "Cursor", kind: .rules, format: .directory),
        MarkerSpec(".cursor/skills", toolId: "cursor", toolName: "Cursor", kind: .skills, format: .directory),
        MarkerSpec(".cursorrules", toolId: "cursor", toolName: "Cursor", kind: .rules, format: .markdown),
        MarkerSpec(".vscode/mcp.json", toolId: "vscode-mcp", toolName: "VS Code", kind: .mcp, format: .json, allowJSONC: true, mcpKeyPath: "servers"),
        MarkerSpec(".vscode/settings.json", toolId: "vscode-mcp", toolName: "VS Code", kind: .settings, format: .json, allowJSONC: true),
        MarkerSpec(".windsurf/rules", toolId: "windsurf", toolName: "Windsurf", kind: .rules, format: .directory),
        MarkerSpec(".windsurfrules", toolId: "windsurf", toolName: "Windsurf", kind: .rules, format: .markdown),
        MarkerSpec(".github/copilot-instructions.md", toolId: "github-copilot", toolName: "GitHub Copilot", kind: .rules, format: .markdown),
        MarkerSpec(".agents/skills", toolId: "shared-agents", toolName: "Shared Agent Assets (~/.agents)", kind: .skills, format: .directory),
        MarkerSpec(".agents", toolId: "shared-agents", toolName: "Shared Agent Assets (~/.agents)", kind: .skills, format: .directory)
    ]

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public static func defaultWorkspaceRoots(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let projects = homeDirectory.appendingPathComponent("Projects", isDirectory: true)
        if FileManager.default.fileExists(atPath: projects.path) {
            return ["~/Projects"]
        }
        return []
    }

    public func scan(userScan: ScanResult, workspaceRoots: [String]) -> ProjectScopeScanResult {
        let fm = FileManager.default
        var sourcesByPath: [String: Set<ProjectRegistrationSource>] = [:]
        var rawPathByStdPath: [String: String] = [:]

        // 1. Registered projects from ~/.claude.json
        let claudeTool = userScan.tools.first { $0.id == "claude-code" }
        let claudeProjectsDict = claudeTool?.item(withId: "claude-json")?.parsedValue?.value(atPathSegments: ["projects"])?.objectValue ?? [:]
        var claudeEmbeddedMCPByStdPath: [String: [MCPServerEntry]] = [:]

        for (rawPath, value) in claudeProjectsDict {
            let stdPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            sourcesByPath[stdPath, default: []].insert(.claudeJSON)
            rawPathByStdPath[stdPath] = rawPath

            if let mcpObj = value.value(atPathSegments: ["mcpServers"])?.objectValue, !mcpObj.isEmpty {
                let entries = ScannerService.extractMCPServers(
                    from: mcpObj,
                    toolId: "claude-code",
                    toolName: "Claude Code",
                    sourceItemId: "claude-json",
                    sourcePath: "~/.claude.json (project: \(URL(fileURLWithPath: rawPath).lastPathComponent))"
                )
                claudeEmbeddedMCPByStdPath[stdPath] = entries
            }
        }

        // 2. Registered projects from ~/.codex/config.toml
        let codexTool = userScan.tools.first { $0.id == "codex" }
        let codexProjectsDict = codexTool?.item(withId: "config-toml")?.parsedValue?.value(atPathSegments: ["projects"])?.objectValue ?? [:]
        for rawPath in codexProjectsDict.keys {
            let stdPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            sourcesByPath[stdPath, default: []].insert(.codexTOML)
            if rawPathByStdPath[stdPath] == nil {
                rawPathByStdPath[stdPath] = rawPath
            }
        }

        // 3. Immediate subdirectories in workspace roots containing AI config markers
        for root in workspaceRoots {
            let rootURL = PathUtilities.expandTilde(root, homeDirectory: homeDirectory)
            guard let children = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsPackageDescendants]
            ) else {
                continue
            }
            for child in children {
                let name = child.lastPathComponent
                if name.hasPrefix(".") { continue }
                guard PathUtilities.isDirectory(at: child) else { continue }
                let hasMarker = Self.projectMarkers.contains { spec in
                    PathUtilities.entryExists(at: child.appendingPathComponent(spec.relativePath))
                }
                if hasMarker {
                    let stdPath = child.standardizedFileURL.path
                    sourcesByPath[stdPath, default: []].insert(.workspaceFolder)
                    if rawPathByStdPath[stdPath] == nil {
                        rawPathByStdPath[stdPath] = stdPath
                    }
                }
            }
        }

        var discovered: [DiscoveredProject] = []
        var allDiagnostics: [DiagnosticIssue] = []

        for stdPath in sourcesByPath.keys.sorted() {
            let rawPath = rawPathByStdPath[stdPath] ?? stdPath
            let projectURL = URL(fileURLWithPath: stdPath, isDirectory: true)
            let name = projectURL.lastPathComponent.isEmpty ? stdPath : projectURL.lastPathComponent
            let displayPath = PathUtilities.contractTilde(projectURL, homeDirectory: homeDirectory)
            let sources = Array(sourcesByPath[stdPath] ?? []).sorted { $0.rawValue < $1.rawValue }
            let exists = PathUtilities.isDirectory(at: projectURL)

            var projectDiagnostics: [DiagnosticIssue] = []

            if !exists {
                for src in sources where src != .workspaceFolder {
                    let toolId = src.toolId ?? "claude-code"
                    let toolName = src == .claudeJSON ? "Claude Code" : "Codex"
                    let configPath = src == .claudeJSON ? "~/.claude.json" : "~/.codex/config.toml"
                    let issue = DiagnosticIssue(
                        severity: .warning,
                        kind: .staleProjectEntry,
                        toolId: toolId,
                        toolName: toolName,
                        itemId: src == .claudeJSON ? "claude-json" : "config-toml",
                        scopeLabel: name,
                        projectPath: rawPath,
                        title: "Stale project path in \(toolName): \(name)",
                        detail: "Registered project directory '\(displayPath)' no longer exists on disk.",
                        path: configPath
                    )
                    projectDiagnostics.append(issue)
                }

                discovered.append(DiscoveredProject(
                    name: name,
                    path: rawPath,
                    displayPath: displayPath,
                    directoryExists: false,
                    registrationSources: sources,
                    items: [],
                    mcpServers: claudeEmbeddedMCPByStdPath[stdPath] ?? [],
                    overridesUserSettings: [],
                    diagnostics: projectDiagnostics
                ))
                allDiagnostics.append(contentsOf: projectDiagnostics)
                continue
            }

            // Scan markers inside project directory
            var projectItems: [ProjectConfigItem] = []
            var projectMCPs: [MCPServerEntry] = claudeEmbeddedMCPByStdPath[stdPath] ?? []
            var hasAgentsSkillsSubdir = false

            for spec in Self.projectMarkers {
                if spec.relativePath == ".agents" && hasAgentsSkillsSubdir {
                    continue
                }
                let itemURL = projectURL.appendingPathComponent(spec.relativePath)
                guard PathUtilities.entryExists(at: itemURL) else { continue }
                if spec.relativePath == ".agents/skills" {
                    hasAgentsSkillsSubdir = true
                }

                let symInfo = PathUtilities.inspectSymlink(at: itemURL)
                if symInfo.isSymlink && symInfo.isBroken {
                    let issue = DiagnosticIssue(
                        severity: .warning,
                        kind: .brokenSymlink,
                        toolId: spec.toolId,
                        toolName: spec.toolName,
                        symlinkTarget: symInfo.target,
                        scopeLabel: name,
                        projectPath: stdPath,
                        title: "Broken symlink in project \(name): \(spec.relativePath)",
                        detail: "Target '\(symInfo.target ?? "unknown")' does not exist.",
                        path: itemURL.path
                    )
                    projectDiagnostics.append(issue)
                    projectItems.append(ProjectConfigItem(
                        projectPath: stdPath,
                        relativePath: spec.relativePath,
                        resolvedURL: itemURL,
                        toolId: spec.toolId,
                        toolName: spec.toolName,
                        kind: spec.kind,
                        format: spec.format,
                        size: 0,
                        modifiedAt: nil,
                        symlinkInfo: symInfo,
                        parseError: "Broken symlink -> \(symInfo.target ?? "unknown")",
                        parsedValue: nil
                    ))
                    continue
                }

                let isDir = PathUtilities.isDirectory(at: itemURL)
                let attrs = try? fm.attributesOfItem(atPath: itemURL.path)
                let modDate = attrs?[.modificationDate] as? Date
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                if isDir || spec.format == .directory {
                    let children = (try? fm.contentsOfDirectory(atPath: itemURL.path))?.filter { $0 != ".DS_Store" } ?? []
                    for childName in children {
                        let childURL = itemURL.appendingPathComponent(childName)
                        let childSym = PathUtilities.inspectSymlink(at: childURL)
                        if childSym.isSymlink && childSym.isBroken {
                            projectDiagnostics.append(DiagnosticIssue(
                                severity: .warning,
                                kind: .brokenSymlink,
                                toolId: spec.toolId,
                                toolName: spec.toolName,
                                symlinkTarget: childSym.target,
                                scopeLabel: name,
                                projectPath: stdPath,
                                assetName: childName,
                                title: "Broken symlink in \(name)/\(spec.relativePath)",
                                detail: "\(childName) -> \(childSym.target ?? "unknown")",
                                path: childURL.path
                            ))
                        }
                    }

                    projectItems.append(ProjectConfigItem(
                        projectPath: stdPath,
                        relativePath: spec.relativePath,
                        resolvedURL: itemURL,
                        toolId: spec.toolId,
                        toolName: spec.toolName,
                        kind: spec.kind,
                        format: .directory,
                        size: size,
                        modifiedAt: modDate,
                        symlinkInfo: symInfo,
                        parseError: nil,
                        parsedValue: nil,
                        childCount: children.count
                    ))
                    continue
                }

                var parsedValue: ConfigValue?
                var parseError: String?

                if spec.format == .json || spec.format == .toml {
                    do {
                        let data = try Data(contentsOf: itemURL)
                        if spec.format == .json {
                            parsedValue = try JSONCodec.parse(data, allowJSONC: spec.allowJSONC)
                        } else {
                            parsedValue = try TOMLCodec.parse(data)
                        }
                    } catch {
                        parseError = error.localizedDescription
                        projectDiagnostics.append(DiagnosticIssue(
                            severity: .error,
                            kind: .parseError,
                            toolId: spec.toolId,
                            toolName: spec.toolName,
                            scopeLabel: name,
                            projectPath: stdPath,
                            title: "Parse error in \(name)/\(spec.relativePath)",
                            detail: error.localizedDescription,
                            path: itemURL.path
                        ))
                    }
                }

                if let parsedValue {
                    if let keyPath = spec.mcpKeyPath,
                       let mcpObj = parsedValue.value(atKeyPath: keyPath)?.objectValue {
                        let extracted = ScannerService.extractMCPServers(
                            from: mcpObj,
                            toolId: spec.toolId,
                            toolName: spec.toolName,
                            sourceItemId: "project::\(spec.relativePath)",
                            sourcePath: "\(displayPath)/\(spec.relativePath)"
                        )
                        projectMCPs.append(contentsOf: extracted)
                    }

                    if spec.toolId == "claude-code" && spec.kind == .settings {
                        let hookIssues = ScannerService.validateHooks(
                            in: parsedValue,
                            toolId: spec.toolId,
                            toolName: spec.toolName,
                            itemId: "project::\(spec.relativePath)",
                            path: itemURL.path,
                            homeDirectory: homeDirectory,
                            scopeLabel: name,
                            projectPath: stdPath
                        )
                        projectDiagnostics.append(contentsOf: hookIssues)
                    }
                }

                projectItems.append(ProjectConfigItem(
                    projectPath: stdPath,
                    relativePath: spec.relativePath,
                    resolvedURL: itemURL,
                    toolId: spec.toolId,
                    toolName: spec.toolName,
                    kind: spec.kind,
                    format: spec.format,
                    size: size,
                    modifiedAt: modDate,
                    symlinkInfo: symInfo,
                    parseError: parseError,
                    parsedValue: parsedValue
                ))
            }

            // Validate project-level MCP commands
            for entry in projectMCPs {
                if let issueInfo = ScannerService.validateMCPServer(entry, homeDirectory: homeDirectory, projectDirectory: projectURL) {
                    projectDiagnostics.append(DiagnosticIssue(
                        severity: issueInfo.severity,
                        kind: .brokenMCPCommand,
                        toolId: entry.toolId,
                        toolName: entry.toolName,
                        itemId: entry.sourceItemId,
                        mcpServerName: entry.name,
                        scopeLabel: name,
                        projectPath: stdPath,
                        title: "Broken project MCP '\(entry.name)' in \(name)",
                        detail: issueInfo.reason,
                        path: entry.sourcePath
                    ))
                }
            }

            // Detect User <-> Project overrides & conflicts
            let overrides = computeOverrides(
                projectName: name,
                projectPath: stdPath,
                projectItems: projectItems,
                projectMCPs: projectMCPs,
                userScan: userScan,
                diagnostics: &projectDiagnostics
            )

            discovered.append(DiscoveredProject(
                name: name,
                path: rawPath,
                displayPath: displayPath,
                directoryExists: true,
                registrationSources: sources,
                items: projectItems,
                mcpServers: projectMCPs,
                overridesUserSettings: overrides,
                diagnostics: projectDiagnostics
            ))
            allDiagnostics.append(contentsOf: projectDiagnostics)
        }

        // Sort: stale or conflicted/populated projects first, then alphabetically
        let sortedProjects = discovered.sorted { lhs, rhs in
            let lScore = (!lhs.directoryExists ? 3 : 0) + (lhs.hasConflictsOrErrors ? 2 : 0) + (lhs.items.isEmpty && lhs.mcpServers.isEmpty ? 0 : 1)
            let rScore = (!rhs.directoryExists ? 3 : 0) + (rhs.hasConflictsOrErrors ? 2 : 0) + (rhs.items.isEmpty && rhs.mcpServers.isEmpty ? 0 : 1)
            if lScore != rScore { return lScore > rScore }
            return lhs.name.lowercased() < rhs.name.lowercased()
        }

        return ProjectScopeScanResult(
            scannedAt: Date(),
            workspaceRoots: workspaceRoots,
            projects: sortedProjects,
            diagnostics: allDiagnostics
        )
    }

    private func computeOverrides(
        projectName: String,
        projectPath: String,
        projectItems: [ProjectConfigItem],
        projectMCPs: [MCPServerEntry],
        userScan: ScanResult,
        diagnostics: inout [DiagnosticIssue]
    ) -> [ScopeOverrideEntry] {
        var overrides: [ScopeOverrideEntry] = []

        // 1. MCP overrides/conflicts against User-level MCPs
        let userMCPByName = Dictionary(grouping: userScan.mcpServers, by: \.name)
        for projMCP in projectMCPs {
            let userMatches = userMCPByName[projMCP.name] ?? []
            if let sameToolUser = userMatches.first(where: { $0.toolId == projMCP.toolId }) ?? userMatches.first {
                let userSummary = summarizeMCP(sameToolUser)
                let projSummary = summarizeMCP(projMCP)
                let differs = sameToolUser.comparisonSignature != projMCP.comparisonSignature
                overrides.append(ScopeOverrideEntry(
                    category: "MCP Server",
                    toolId: projMCP.toolId,
                    toolName: projMCP.toolName,
                    keyName: projMCP.name,
                    userValue: userSummary,
                    projectValue: projSummary,
                    projectPath: projectPath,
                    projectName: projectName,
                    isConflict: differs
                ))
                if differs {
                    diagnostics.append(DiagnosticIssue(
                        severity: .warning,
                        kind: .scopeConflict,
                        toolId: projMCP.toolId,
                        toolName: projMCP.toolName,
                        mcpServerName: projMCP.name,
                        scopeLabel: projectName,
                        projectPath: projectPath,
                        title: "User vs Project MCP conflict: \(projMCP.name)",
                        detail: "Project '\(projectName)' overrides User '\(sameToolUser.toolName)' MCP '\(projMCP.name)' (\(userSummary) -> \(projSummary)).",
                        path: projMCP.sourcePath
                    ))
                }
            } else {
                overrides.append(ScopeOverrideEntry(
                    category: "MCP Server",
                    toolId: projMCP.toolId,
                    toolName: projMCP.toolName,
                    keyName: projMCP.name,
                    userValue: nil,
                    projectValue: summarizeMCP(projMCP),
                    projectPath: projectPath,
                    projectName: projectName,
                    isConflict: false
                ))
            }
        }

        // 2. Claude Code project settings (.claude/settings.json & .claude/settings.local.json)
        let userClaudeSettings = userScan.tools.first(where: { $0.id == "claude-code" })?.item(withId: "settings")?.parsedValue
        let claudeKeys: [(keyPath: String, label: String)] = [
            ("model", "Model"),
            ("effortLevel", "Effort Level"),
            ("permissions.defaultMode", "Approval Mode")
        ]
        for item in projectItems where item.toolId == "claude-code" && item.kind == .settings {
            guard let projParsed = item.parsedValue else { continue }
            for spec in claudeKeys {
                guard let projVal = projParsed.value(atKeyPath: spec.keyPath)?.displayString else { continue }
                let userVal = userClaudeSettings?.value(atKeyPath: spec.keyPath)?.displayString
                let isConflict = (userVal != nil && userVal != projVal)
                overrides.append(ScopeOverrideEntry(
                    category: item.relativePath,
                    toolId: "claude-code",
                    toolName: "Claude Code",
                    keyName: spec.label,
                    userValue: userVal,
                    projectValue: projVal,
                    projectPath: projectPath,
                    projectName: projectName,
                    isConflict: isConflict
                ))
            }
        }

        // 3. Codex project settings (.codex/config.toml)
        let userCodexSettings = userScan.tools.first(where: { $0.id == "codex" })?.item(withId: "config-toml")?.parsedValue
        let codexKeys: [(keyPath: String, label: String)] = [
            ("model", "Model"),
            ("model_reasoning_effort", "Reasoning Effort"),
            ("approval_policy", "Approval Policy"),
            ("sandbox_mode", "Sandbox Mode")
        ]
        for item in projectItems where item.toolId == "codex" && item.kind == .settings {
            guard let projParsed = item.parsedValue else { continue }
            for spec in codexKeys {
                guard let projVal = projParsed.value(atKeyPath: spec.keyPath)?.displayString else { continue }
                let userVal = userCodexSettings?.value(atKeyPath: spec.keyPath)?.displayString
                let isConflict = (userVal != nil && userVal != projVal)
                overrides.append(ScopeOverrideEntry(
                    category: item.relativePath,
                    toolId: "codex",
                    toolName: "Codex",
                    keyName: spec.label,
                    userValue: userVal,
                    projectValue: projVal,
                    projectPath: projectPath,
                    projectName: projectName,
                    isConflict: isConflict
                ))
            }
        }

        return overrides
    }

    private func summarizeMCP(_ entry: MCPServerEntry) -> String {
        let target: String
        if let cmd = entry.command {
            target = ([cmd] + entry.args).joined(separator: " ")
        } else {
            target = entry.url ?? entry.transport
        }
        return entry.disabled ? "\(target) [disabled]" : target
    }
}
