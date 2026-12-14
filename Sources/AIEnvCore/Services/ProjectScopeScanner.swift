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

    private static let manifestMarkers: [String] = [
        "Package.swift",
        "package.json",
        "pyproject.toml",
        "Cargo.toml",
        "go.mod",
        ".git"
    ]

    private static let projectMarkers: [MarkerSpec] = [
        // Claude Code
        MarkerSpec("CLAUDE.md", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .markdown),
        MarkerSpec("CLAUDE.local.md", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .markdown),
        MarkerSpec(".mcp.json", toolId: "claude-code", toolName: "Claude Code", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".claude/settings.json", toolId: "claude-code", toolName: "Claude Code", kind: .settings, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".claude/settings.local.json", toolId: "claude-code", toolName: "Claude Code", kind: .settings, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".claude/rules", toolId: "claude-code", toolName: "Claude Code", kind: .rules, format: .directory),
        MarkerSpec(".claude/skills", toolId: "claude-code", toolName: "Claude Code", kind: .skills, format: .directory),
        MarkerSpec(".claude/commands", toolId: "claude-code", toolName: "Claude Code", kind: .prompts, format: .directory),
        MarkerSpec(".claude/agents", toolId: "claude-code", toolName: "Claude Code", kind: .agents, format: .directory),
        MarkerSpec(".claude/hooks", toolId: "claude-code", toolName: "Claude Code", kind: .hooks, format: .directory),

        // Codex
        MarkerSpec("AGENTS.md", toolId: "codex", toolName: "Codex", kind: .rules, format: .markdown),
        MarkerSpec("AGENTS.override.md", toolId: "codex", toolName: "Codex", kind: .rules, format: .markdown),
        MarkerSpec(".codex/config.toml", toolId: "codex", toolName: "Codex", kind: .settings, format: .toml, mcpKeyPath: "mcp_servers"),
        MarkerSpec(".codex/rules", toolId: "codex", toolName: "Codex", kind: .rules, format: .directory),
        MarkerSpec(".codex/skills", toolId: "codex", toolName: "Codex", kind: .skills, format: .directory),
        MarkerSpec(".codex/prompts", toolId: "codex", toolName: "Codex", kind: .prompts, format: .directory),

        // Gemini CLI
        MarkerSpec("GEMINI.md", toolId: "gemini-cli", toolName: "Gemini CLI", kind: .rules, format: .markdown),
        MarkerSpec(".gemini/settings.json", toolId: "gemini-cli", toolName: "Gemini CLI", kind: .settings, format: .json, mcpKeyPath: "mcpServers"),

        // Cursor
        MarkerSpec(".cursorrules", toolId: "cursor", toolName: "Cursor", kind: .rules, format: .markdown),
        MarkerSpec(".cursor/rules", toolId: "cursor", toolName: "Cursor", kind: .rules, format: .directory),
        MarkerSpec(".cursor/mcp.json", toolId: "cursor", toolName: "Cursor", kind: .mcp, format: .json, allowJSONC: true, mcpKeyPath: "mcpServers"),
        MarkerSpec(".cursor/skills", toolId: "cursor", toolName: "Cursor", kind: .skills, format: .directory),
        MarkerSpec(".cursor/commands", toolId: "cursor", toolName: "Cursor", kind: .prompts, format: .directory),
        MarkerSpec(".cursor/hooks.json", toolId: "cursor", toolName: "Cursor", kind: .hooks, format: .json, allowJSONC: true),

        // VS Code
        MarkerSpec(".vscode/mcp.json", toolId: "vscode-mcp", toolName: "VS Code", kind: .mcp, format: .json, allowJSONC: true, mcpKeyPath: "servers"),
        MarkerSpec(".vscode/settings.json", toolId: "vscode-mcp", toolName: "VS Code", kind: .settings, format: .json, allowJSONC: true),

        // Windsurf
        MarkerSpec(".windsurfrules", toolId: "windsurf", toolName: "Windsurf", kind: .rules, format: .markdown),
        MarkerSpec(".windsurf/rules", toolId: "windsurf", toolName: "Windsurf", kind: .rules, format: .directory),
        MarkerSpec(".windsurf/mcp_config.json", toolId: "windsurf", toolName: "Windsurf", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),

        // GitHub Copilot
        MarkerSpec(".github/copilot-instructions.md", toolId: "github-copilot", toolName: "GitHub Copilot", kind: .rules, format: .markdown),
        MarkerSpec(".github/instructions", toolId: "github-copilot", toolName: "GitHub Copilot", kind: .rules, format: .directory),
        MarkerSpec(".github/agents", toolId: "github-copilot", toolName: "GitHub Copilot", kind: .agents, format: .directory),
        MarkerSpec(".github/prompts", toolId: "github-copilot", toolName: "GitHub Copilot", kind: .prompts, format: .directory),

        // Kiro
        MarkerSpec(".kiro/steering", toolId: "kiro", toolName: "Kiro", kind: .rules, format: .directory),
        MarkerSpec(".kiro/settings/mcp.json", toolId: "kiro", toolName: "Kiro", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),
        MarkerSpec(".kiro/hooks", toolId: "kiro", toolName: "Kiro", kind: .hooks, format: .directory),

        // Roo Code
        MarkerSpec(".roo/rules", toolId: "roo-code", toolName: "Roo Code", kind: .rules, format: .directory),
        MarkerSpec(".roo/mcp.json", toolId: "roo-code", toolName: "Roo Code", kind: .mcp, format: .json, mcpKeyPath: "mcpServers"),

        // Cline
        MarkerSpec(".clinerules", toolId: "cline", toolName: "Cline", kind: .rules, format: .markdown),

        // Aider
        MarkerSpec("CONVENTIONS.md", toolId: "aider", toolName: "Aider", kind: .rules, format: .markdown),
        MarkerSpec(".aider.conf.yml", toolId: "aider", toolName: "Aider", kind: .settings, format: .yaml),

        // Continue
        MarkerSpec(".continue/config.yaml", toolId: "continue", toolName: "Continue", kind: .settings, format: .yaml),
        MarkerSpec(".continue/config.json", toolId: "continue", toolName: "Continue", kind: .settings, format: .json, allowJSONC: true),

        // OpenCode, Amp, Zed AI
        MarkerSpec("opencode.json", toolId: "opencode", toolName: "OpenCode", kind: .settings, format: .json, allowJSONC: true, mcpKeyPath: "mcp"),
        MarkerSpec(".amp/settings.json", toolId: "amp", toolName: "Amp", kind: .settings, format: .json, mcpKeyPath: "amp.mcpServers"),
        MarkerSpec(".zed/settings.json", toolId: "zed-ai", toolName: "Zed AI", kind: .settings, format: .json, allowJSONC: true, mcpKeyPath: "context_servers"),

        // Shared Agent Assets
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

    public func scan(
        userScan: ScanResult,
        workspaceRoots: [String],
        registry: ProjectRegistryData? = nil
    ) -> ProjectScopeScanResult {
        let fm = FileManager.default
        var sourcesByPath: [String: Set<ProjectRegistrationSource>] = [:]
        var rawPathByStdPath: [String: String] = [:]

        let hiddenStdPaths = Set((registry?.hiddenPaths ?? []).map {
            PathUtilities.expandTilde($0, homeDirectory: homeDirectory).standardizedFileURL.path
        })

        // 1. Registered projects from ~/.claude.json
        let claudeEmbeddedMCPByStdPath = collectClaudeProjects(
            from: userScan,
            sourcesByPath: &sourcesByPath,
            rawPathByStdPath: &rawPathByStdPath
        )

        // 2. Registered projects from ~/.codex/config.toml
        collectCodexProjects(
            from: userScan,
            sourcesByPath: &sourcesByPath,
            rawPathByStdPath: &rawPathByStdPath
        )

        // 3. Immediate subdirectories in workspace roots containing AI config markers or project manifests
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
                let stdPath = child.standardizedFileURL.path
                if hiddenStdPaths.contains(stdPath) { continue }

                let hasHarnessMarker = Self.projectMarkers.contains { spec in
                    PathUtilities.entryExists(at: child.appendingPathComponent(spec.relativePath))
                }
                let hasProjectManifest = Self.manifestMarkers.contains { marker in
                    PathUtilities.entryExists(at: child.appendingPathComponent(marker))
                }
                if hasHarnessMarker || hasProjectManifest {
                    sourcesByPath[stdPath, default: []].insert(.workspaceFolder)
                    if rawPathByStdPath[stdPath] == nil {
                        rawPathByStdPath[stdPath] = stdPath
                    }
                }
            }
        }

        // 4. Manually registered projects from ProjectRegistryService
        for rawManual in registry?.registeredPaths ?? [] {
            let manualURL = PathUtilities.expandTilde(rawManual, homeDirectory: homeDirectory)
            let stdPath = manualURL.standardizedFileURL.path
            sourcesByPath[stdPath, default: []].insert(.manual)
            if rawPathByStdPath[stdPath] == nil {
                rawPathByStdPath[stdPath] = stdPath
            }
        }

        let baseline = computeInheritedBaseline(from: userScan)
        let manualStdPaths = Set((registry?.registeredPaths ?? []).map {
            PathUtilities.expandTilde($0, homeDirectory: homeDirectory).standardizedFileURL.path
        })
        var discovered: [DiscoveredProject] = []
        var allDiagnostics: [DiagnosticIssue] = []

        for stdPath in sourcesByPath.keys.sorted() {
            if hiddenStdPaths.contains(stdPath) && !manualStdPaths.contains(stdPath) {
                continue
            }
            let rawPath = rawPathByStdPath[stdPath] ?? stdPath
            let sources = Array(sourcesByPath[stdPath] ?? []).sorted { $0.rawValue < $1.rawValue }
            let project = scanProjectAt(
                stdPath: stdPath,
                rawPath: rawPath,
                sources: sources,
                embeddedClaudeMCPs: claudeEmbeddedMCPByStdPath[stdPath] ?? [],
                userScan: userScan,
                inheritedBaseline: baseline
            )
            discovered.append(project)
            allDiagnostics.append(contentsOf: project.diagnostics)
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

    public func scanSingleProject(at projectURL: URL, userScan: ScanResult) -> DiscoveredProject {
        var sourcesByPath: [String: Set<ProjectRegistrationSource>] = [:]
        var rawPathByStdPath: [String: String] = [:]
        let claudeEmbedded = collectClaudeProjects(
            from: userScan,
            sourcesByPath: &sourcesByPath,
            rawPathByStdPath: &rawPathByStdPath
        )
        collectCodexProjects(
            from: userScan,
            sourcesByPath: &sourcesByPath,
            rawPathByStdPath: &rawPathByStdPath
        )

        let stdPath = projectURL.standardizedFileURL.path
        var sources = Array(sourcesByPath[stdPath] ?? [])
        if sources.isEmpty {
            sources = [.manual]
        }
        let rawPath = rawPathByStdPath[stdPath] ?? stdPath
        let baseline = computeInheritedBaseline(from: userScan)

        return scanProjectAt(
            stdPath: stdPath,
            rawPath: rawPath,
            sources: sources.sorted { $0.rawValue < $1.rawValue },
            embeddedClaudeMCPs: claudeEmbedded[stdPath] ?? [],
            userScan: userScan,
            inheritedBaseline: baseline
        )
    }

    // MARK: - Private Discovery & Scanning

    private func collectClaudeProjects(
        from userScan: ScanResult,
        sourcesByPath: inout [String: Set<ProjectRegistrationSource>],
        rawPathByStdPath: inout [String: String]
    ) -> [String: [MCPServerEntry]] {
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
        return claudeEmbeddedMCPByStdPath
    }

    private func collectCodexProjects(
        from userScan: ScanResult,
        sourcesByPath: inout [String: Set<ProjectRegistrationSource>],
        rawPathByStdPath: inout [String: String]
    ) {
        let codexTool = userScan.tools.first { $0.id == "codex" }
        let codexProjectsDict = codexTool?.item(withId: "config-toml")?.parsedValue?.value(atPathSegments: ["projects"])?.objectValue ?? [:]
        for rawPath in codexProjectsDict.keys {
            let stdPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            sourcesByPath[stdPath, default: []].insert(.codexTOML)
            if rawPathByStdPath[stdPath] == nil {
                rawPathByStdPath[stdPath] = rawPath
            }
        }
    }

    private func computeInheritedBaseline(from userScan: ScanResult) -> InheritedGlobalBaseline {
        let globalTools = userScan.installedTools.map(\.id).sorted()
        let globalMCPs = Array(Set(userScan.mcpServers.filter { !$0.disabled }.map(\.name))).sorted()
        var skillNames: Set<String> = []
        for tool in userScan.installedTools {
            for item in tool.items where item.exists && item.isDirectory && item.rule.kind == .skills {
                for child in item.children {
                    skillNames.insert(child.name)
                }
            }
        }
        return InheritedGlobalBaseline(
            inheritedGlobalTools: globalTools,
            inheritedGlobalMCPNames: globalMCPs,
            inheritedGlobalSkillNames: skillNames.sorted()
        )
    }

    private func scanProjectAt(
        stdPath: String,
        rawPath: String,
        sources: [ProjectRegistrationSource],
        embeddedClaudeMCPs: [MCPServerEntry],
        userScan: ScanResult,
        inheritedBaseline: InheritedGlobalBaseline
    ) -> DiscoveredProject {
        let fm = FileManager.default
        let projectURL = URL(fileURLWithPath: stdPath, isDirectory: true)
        let name = projectURL.lastPathComponent.isEmpty ? stdPath : projectURL.lastPathComponent
        let displayPath = PathUtilities.contractTilde(projectURL, homeDirectory: homeDirectory)
        let exists = PathUtilities.isDirectory(at: projectURL)

        var projectDiagnostics: [DiagnosticIssue] = []

        if !exists {
            for src in sources where src == .claudeJSON || src == .codexTOML {
                let toolId = src.toolId ?? "claude-code"
                let toolName = src == .claudeJSON ? "Claude Code" : "Codex"
                let configPath = src == .claudeJSON ? "~/.claude.json" : "~/.codex/config.toml"
                projectDiagnostics.append(DiagnosticIssue(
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
                ))
            }

            return DiscoveredProject(
                name: name,
                path: rawPath,
                displayPath: displayPath,
                directoryExists: false,
                registrationSources: sources,
                items: [],
                mcpServers: embeddedClaudeMCPs,
                overridesUserSettings: [],
                diagnostics: projectDiagnostics,
                inheritedBaseline: inheritedBaseline
            )
        }

        var projectItems: [ProjectConfigItem] = []
        var projectMCPs: [MCPServerEntry] = embeddedClaudeMCPs
        var hasAgentsSkillsSubdir = false
        var seenRelativePaths: Set<String> = []

        for spec in Self.projectMarkers {
            if spec.relativePath == ".agents" && hasAgentsSkillsSubdir {
                continue
            }
            let itemURL = projectURL.appendingPathComponent(spec.relativePath)
            guard PathUtilities.entryExists(at: itemURL) else { continue }
            guard seenRelativePaths.insert(spec.relativePath).inserted else { continue }

            if spec.relativePath == ".agents/skills" {
                hasAgentsSkillsSubdir = true
            }

            let symInfo = PathUtilities.inspectSymlink(at: itemURL)
            if symInfo.isSymlink && symInfo.isBroken {
                projectDiagnostics.append(DiagnosticIssue(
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
                ))
                projectItems.append(ProjectConfigItem(
                    projectPath: stdPath,
                    relativePath: spec.relativePath,
                    resolvedURL: itemURL,
                    toolId: spec.toolId,
                    toolName: spec.toolName,
                    kind: spec.kind,
                    format: spec.format,
                    allowJSONC: spec.allowJSONC,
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
                    allowJSONC: spec.allowJSONC,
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

            if spec.format == .json || spec.format == .toml || spec.format == .yaml {
                let projectURL = URL(fileURLWithPath: stdPath, isDirectory: true).standardizedFileURL
                let agentsHubURL = homeDirectory.appendingPathComponent(".agents", isDirectory: true).standardizedFileURL
                let resolvedTarget = symInfo.isSymlink ? itemURL.resolvingSymlinksInPath() : itemURL
                let withinAllowedRoot = !symInfo.isSymlink
                    || PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                    || PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL)

                if !withinAllowedRoot {
                    let msg = "Symlink target escapes project root and ~/.agents"
                    parseError = msg
                    projectDiagnostics.append(DiagnosticIssue(
                        severity: .warning,
                        kind: .brokenSymlink,
                        toolId: spec.toolId,
                        toolName: spec.toolName,
                        symlinkTarget: symInfo.target,
                        scopeLabel: name,
                        projectPath: stdPath,
                        title: "External symlink skipped in \(name)/\(spec.relativePath)",
                        detail: msg,
                        path: itemURL.path
                    ))
                } else {
                    do {
                        let data = try PathUtilities.safeReadData(at: itemURL)
                        switch spec.format {
                        case .json:
                            parsedValue = try JSONCodec.parse(data, allowJSONC: spec.allowJSONC)
                        case .toml:
                            parsedValue = try TOMLCodec.parse(data)
                        case .yaml:
                            guard let yamlText = String(data: data, encoding: .utf8) else {
                                throw ConfigCodecError.invalidUTF8
                            }
                            let validation = YAMLValidator.validate(yamlText)
                            if !validation.isValid {
                                let linePrefix = validation.line.map { "Line \($0): " } ?? ""
                                let msg = "\(linePrefix)\(validation.message ?? "Invalid YAML syntax")"
                                parseError = msg
                                projectDiagnostics.append(DiagnosticIssue(
                                    severity: .error,
                                    kind: .parseError,
                                    toolId: spec.toolId,
                                    toolName: spec.toolName,
                                    scopeLabel: name,
                                    projectPath: stdPath,
                                    title: "Parse error in \(name)/\(spec.relativePath)",
                                    detail: msg,
                                    path: itemURL.path
                                ))
                            }
                        default:
                            break
                        }
                    } catch let readErr as PathReadError {
                        parseError = readErr.localizedDescription
                        projectDiagnostics.append(DiagnosticIssue(
                            severity: .warning,
                            kind: .unreadable,
                            toolId: spec.toolId,
                            toolName: spec.toolName,
                            scopeLabel: name,
                            projectPath: stdPath,
                            title: "File exceeds read limit in \(name): \(spec.relativePath)",
                            detail: readErr.localizedDescription,
                            path: itemURL.path
                        ))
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
            } else if !fm.isReadableFile(atPath: itemURL.path) {
                parseError = "File is not readable (check macOS permissions)"
                projectDiagnostics.append(DiagnosticIssue(
                    severity: .warning,
                    kind: .unreadable,
                    toolId: spec.toolId,
                    toolName: spec.toolName,
                    scopeLabel: name,
                    projectPath: stdPath,
                    title: "Unreadable file in \(name): \(spec.relativePath)",
                    detail: "macOS denied read access to \(spec.relativePath).",
                    path: itemURL.path
                ))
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

                if spec.format == .json && (spec.kind == .hooks || (spec.toolId == "claude-code" && spec.kind == .settings)) {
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
                allowJSONC: spec.allowJSONC,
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

        return DiscoveredProject(
            name: name,
            path: rawPath,
            displayPath: displayPath,
            directoryExists: true,
            registrationSources: sources,
            items: projectItems,
            mcpServers: projectMCPs,
            overridesUserSettings: overrides,
            diagnostics: projectDiagnostics,
            inheritedBaseline: inheritedBaseline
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

        // 4. Gemini CLI project settings (.gemini/settings.json)
        let userGeminiSettings = userScan.tools.first(where: { $0.id == "gemini-cli" })?.item(withId: "settings")?.parsedValue
        let geminiKeys: [(keyPath: String, label: String)] = [
            ("model.name", "Model"),
            ("theme", "Theme")
        ]
        for item in projectItems where item.toolId == "gemini-cli" && item.kind == .settings {
            guard let projParsed = item.parsedValue else { continue }
            for spec in geminiKeys {
                guard let projVal = projParsed.value(atKeyPath: spec.keyPath)?.displayString else { continue }
                let userVal = userGeminiSettings?.value(atKeyPath: spec.keyPath)?.displayString
                let isConflict = (userVal != nil && userVal != projVal)
                overrides.append(ScopeOverrideEntry(
                    category: item.relativePath,
                    toolId: "gemini-cli",
                    toolName: "Gemini CLI",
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
