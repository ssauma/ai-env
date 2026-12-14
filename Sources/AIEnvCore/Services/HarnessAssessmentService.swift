import Foundation

public final class HarnessAssessmentService: Sendable {
    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public func assess(
        project: DiscoveredProject,
        userScan: ScanResult,
        goalProfile: ProjectGoalProfile? = nil
    ) -> ProjectHarnessAssessment {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        let agentsHubURL = homeDirectory.appendingPathComponent(".agents", isDirectory: true).standardizedFileURL
        var findings: [HarnessFinding] = []

        // Missing directory short-circuit
        if !project.directoryExists {
            for src in project.registrationSources where src == .claudeJSON || src == .codexTOML {
                let toolId = src.toolId ?? "claude-code"
                let toolName = src == .claudeJSON ? "Claude Code" : "Codex"
                findings.append(HarnessFinding(
                    severity: .critical,
                    category: .integrity,
                    title: "Missing project directory (\(toolName))",
                    message: "Registered project directory '\(project.displayPath)' does not exist on disk.",
                    targetRelativePath: nil,
                    remediation: "Remove the stale project entry from \(toolName) or restore the project directory.",
                    autoFixKind: .removeStaleProjectEntry(toolId: toolId, projectPath: project.path)
                ))
            }
            if findings.isEmpty {
                findings.append(HarnessFinding(
                    severity: .critical,
                    category: .integrity,
                    title: "Missing project directory",
                    message: "Project directory '\(project.displayPath)' does not exist on disk.",
                    targetRelativePath: nil,
                    remediation: "Remove the project from the registry or restore the folder."
                ))
            }

            let categoryScores = computeCategoryScores(from: findings)
            let overallScore = computeOverallScore(from: categoryScores)
            return ProjectHarnessAssessment(
                projectPath: project.path,
                projectName: project.name,
                assessedAt: Date(),
                healthStatus: .critical,
                overallScore: overallScore,
                categoryScores: categoryScores,
                findings: sortedFindings(findings),
                summary: "Project directory is missing on disk."
            )
        }

        // Collect readable file contents once (guarded by symlink-escape and max-size checks)
        var readableFiles: [(relativePath: String, item: ProjectConfigItem, text: String)] = []
        var alreadyFlaggedSecretPaths: Set<String> = []
        var alreadyFlaggedIntegrityPaths: Set<String> = []

        // 1. Integrity + file reads
        for item in project.items {
            if item.symlinkInfo.isSymlink {
                if item.symlinkInfo.isBroken {
                    alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .integrity,
                        title: "Broken symlink: \(item.relativePath)",
                        message: "Symbolic link '\(item.relativePath)' points to missing target '\(item.symlinkInfo.target ?? "unknown")'.",
                        targetRelativePath: item.relativePath,
                        remediation: "Remove the broken symlink or relink it to a valid target.",
                        autoFixKind: .removeBrokenSymlink(path: item.resolvedURL.path)
                    ))
                    continue
                }

                let resolvedTarget = item.resolvedURL.resolvingSymlinksInPath()
                let withinProject = PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                let withinAgentsHub = PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL)
                if !withinProject && !withinAgentsHub {
                    alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .integrity,
                        title: "Symlink escapes project boundary: \(item.relativePath)",
                        message: "Symlink '\(item.relativePath)' resolves outside the project directory and shared ~/.agents hub.",
                        targetRelativePath: item.relativePath,
                        remediation: "Replace this external symlink with a project-local file or a link inside ~/.agents."
                    ))
                    continue
                }
            } else if !PathUtilities.isWithinDirectory(item.resolvedURL, root: projectURL) {
                alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .integrity,
                    title: "Path escapes project directory: \(item.relativePath)",
                    message: "Item '\(item.relativePath)' resolves outside '\(project.displayPath)'.",
                    targetRelativePath: item.relativePath,
                    remediation: "Keep project harness files within the project root."
                ))
                continue
            }

            if let parseError = item.parseError, !parseError.isEmpty {
                alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                switch item.componentStatus {
                case .unreadable:
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .integrity,
                        title: "Unreadable harness file: \(item.relativePath)",
                        message: SecretRedactor.redactInlineSecrets(parseError),
                        targetRelativePath: item.relativePath,
                        remediation: "Check file permissions or reduce file size below 10 MB."
                    ))
                case .malformed:
                    var autoFix: HarnessAutoFixKind?
                    if item.format == .json && !item.allowJSONC,
                       let rawText = try? PathUtilities.safeReadString(at: item.resolvedURL),
                       (try? JSONCodec.parse(rawText, allowJSONC: true)) != nil {
                        autoFix = .convertJSONCToStrictJSON(path: item.resolvedURL.path)
                    }
                    findings.append(HarnessFinding(
                        severity: .critical,
                        category: .integrity,
                        title: "Syntax error in \(item.relativePath)",
                        message: SecretRedactor.redactInlineSecrets(parseError),
                        targetRelativePath: item.relativePath,
                        remediation: autoFix != nil
                            ? "Strip JSONC comments and trailing commas to produce valid strict JSON."
                            : "Fix the \(item.format.rawValue.uppercased()) syntax error in \(item.relativePath).",
                        autoFixKind: autoFix
                    ))
                default:
                    break
                }
            }

            if item.format == .directory {
                inspectDirectoryItem(
                    item,
                    projectURL: projectURL,
                    agentsHubURL: agentsHubURL,
                    findings: &findings,
                    alreadyFlaggedIntegrityPaths: &alreadyFlaggedIntegrityPaths,
                    alreadyFlaggedSecretPaths: &alreadyFlaggedSecretPaths,
                    readableFiles: &readableFiles
                )
            } else {
                do {
                    let text = try PathUtilities.safeReadString(at: item.resolvedURL)
                    readableFiles.append((item.relativePath, item, text))
                } catch let err as PathReadError {
                    if !alreadyFlaggedIntegrityPaths.contains(item.relativePath) {
                        alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                        findings.append(HarnessFinding(
                            severity: .warning,
                            category: .integrity,
                            title: "Oversized harness file: \(item.relativePath)",
                            message: err.localizedDescription,
                            targetRelativePath: item.relativePath,
                            remediation: "Keep harness configuration files under 10 MB."
                        ))
                    }
                } catch {
                    if !alreadyFlaggedIntegrityPaths.contains(item.relativePath) && item.parseError == nil {
                        alreadyFlaggedIntegrityPaths.insert(item.relativePath)
                        findings.append(HarnessFinding(
                            severity: .warning,
                            category: .integrity,
                            title: "Unreadable harness file: \(item.relativePath)",
                            message: "Could not read '\(item.relativePath)' as UTF-8 text.",
                            targetRelativePath: item.relativePath,
                            remediation: "Verify file permissions and UTF-8 encoding."
                        ))
                    }
                }
            }
        }

        // Also check diagnostics from ProjectScopeScanner for any broken symlinks in subdirectories not already covered
        for diag in project.diagnostics where diag.kind == .brokenSymlink {
            let rel = relativePath(from: diag.path, projectURL: projectURL)
            if let rel, !alreadyFlaggedIntegrityPaths.contains(rel) {
                alreadyFlaggedIntegrityPaths.insert(rel)
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .integrity,
                    title: "Broken symlink: \(rel)",
                    message: SecretRedactor.redactInlineSecrets(diag.detail),
                    targetRelativePath: rel,
                    remediation: "Remove the broken symlink or point it to an existing target.",
                    autoFixKind: diag.path.map { .removeBrokenSymlink(path: $0) }
                ))
            }
        }

        // 2. Security checks
        assessSecurity(
            project: project,
            projectURL: projectURL,
            readableFiles: readableFiles,
            alreadyFlaggedSecretPaths: &alreadyFlaggedSecretPaths,
            findings: &findings
        )

        // 3. MCP & Hooks checks
        assessMCPAndHooks(project: project, findings: &findings)

        // 4. Instructions checks
        let combinedInstructionText = assessInstructions(
            project: project,
            readableFiles: readableFiles,
            findings: &findings
        )

        // 5. Coverage checks
        assessCoverage(
            project: project,
            projectURL: projectURL,
            userScan: userScan,
            findings: &findings
        )

        // 6. Goal Alignment checks
        assessGoalAlignment(
            projectURL: projectURL,
            combinedInstructionText: combinedInstructionText,
            goalProfile: goalProfile,
            findings: &findings
        )

        let sorted = sortedFindings(findings)
        let categoryScores = computeCategoryScores(from: sorted)
        let overallScore = computeOverallScore(from: categoryScores)

        let healthStatus: HarnessHealthStatus
        if project.isHarnessEmpty {
            healthStatus = .empty
        } else if sorted.contains(where: { $0.severity == .critical }) || overallScore < 50 {
            healthStatus = .critical
        } else if sorted.contains(where: { $0.severity == .warning }) || overallScore < 85 {
            healthStatus = .needsAttention
        } else {
            healthStatus = .healthy
        }

        let summary = buildSummary(
            projectName: project.name,
            healthStatus: healthStatus,
            overallScore: overallScore,
            findings: sorted
        )

        return ProjectHarnessAssessment(
            projectPath: project.path,
            projectName: project.name,
            assessedAt: Date(),
            healthStatus: healthStatus,
            overallScore: overallScore,
            categoryScores: categoryScores,
            findings: sorted,
            summary: summary
        )
    }

    // MARK: - Category Evaluators

    private func inspectDirectoryItem(
        _ item: ProjectConfigItem,
        projectURL: URL,
        agentsHubURL: URL,
        findings: inout [HarnessFinding],
        alreadyFlaggedIntegrityPaths: inout Set<String>,
        alreadyFlaggedSecretPaths: inout Set<String>,
        readableFiles: inout [(relativePath: String, item: ProjectConfigItem, text: String)]
    ) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: item.resolvedURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else {
            return
        }

        for childURL in children.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
            let name = childURL.lastPathComponent
            if name == ".DS_Store" { continue }
            let childRelPath = "\(item.relativePath)/\(name)"

            let sym = PathUtilities.inspectSymlink(at: childURL)
            if sym.isSymlink {
                if sym.isBroken {
                    if !alreadyFlaggedIntegrityPaths.contains(childRelPath) {
                        alreadyFlaggedIntegrityPaths.insert(childRelPath)
                        findings.append(HarnessFinding(
                            severity: .warning,
                            category: .integrity,
                            title: "Broken symlink: \(childRelPath)",
                            message: "Symbolic link '\(childRelPath)' points to missing target '\(sym.target ?? "unknown")'.",
                            targetRelativePath: childRelPath,
                            remediation: "Remove the broken symlink or relink it to a valid target.",
                            autoFixKind: .removeBrokenSymlink(path: childURL.path)
                        ))
                    }
                    continue
                }

                let resolvedTarget = childURL.resolvingSymlinksInPath()
                if !PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                    && !PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL) {
                    if !alreadyFlaggedIntegrityPaths.contains(childRelPath) {
                        alreadyFlaggedIntegrityPaths.insert(childRelPath)
                        findings.append(HarnessFinding(
                            severity: .warning,
                            category: .integrity,
                            title: "Symlink escapes project boundary: \(childRelPath)",
                            message: "Symlink '\(childRelPath)' resolves outside the project directory and ~/.agents hub.",
                            targetRelativePath: childRelPath,
                            remediation: "Keep symlinks within the project or ~/.agents."
                        ))
                    }
                    continue
                }
            }

            if !PathUtilities.isDirectory(at: childURL) {
                let ext = childURL.pathExtension.lowercased()
                let format: ConfigFormat
                switch ext {
                case "json", "jsonc": format = .json
                case "toml": format = .toml
                case "yml", "yaml": format = .yaml
                case "md", "markdown", "mdc": format = .markdown
                default: format = .text
                }
                if ["md", "markdown", "mdc", "txt", "json", "jsonc", "toml", "yaml", "yml", "sh", "zsh"].contains(ext) || ext.isEmpty {
                    if let text = try? PathUtilities.safeReadString(at: childURL) {
                        let syntheticItem = ProjectConfigItem(
                            projectPath: item.projectPath,
                            relativePath: childRelPath,
                            resolvedURL: childURL,
                            toolId: item.toolId,
                            toolName: item.toolName,
                            kind: item.kind,
                            format: format,
                            allowJSONC: item.allowJSONC,
                            size: Int64(text.utf8.count),
                            modifiedAt: nil,
                            symlinkInfo: sym,
                            parseError: nil,
                            parsedValue: nil
                        )
                        readableFiles.append((childRelPath, syntheticItem, text))
                    }
                }
            }
        }
    }

    private func assessSecurity(
        project: DiscoveredProject,
        projectURL: URL,
        readableFiles: [(relativePath: String, item: ProjectConfigItem, text: String)],
        alreadyFlaggedSecretPaths: inout Set<String>,
        findings: inout [HarnessFinding]
    ) {
        var filesWithSecrets: Set<String> = []

        // 1. Secret scanning across readable project harness files
        for entry in readableFiles {
            let detected = SecretRedactor.detectSecretFindings(
                in: entry.text,
                path: entry.relativePath,
                format: entry.item.format
            )
            if !detected.isEmpty {
                filesWithSecrets.insert(entry.relativePath)
                if alreadyFlaggedSecretPaths.insert(entry.relativePath).inserted {
                    let details = detected.prefix(3).map { finding in
                        let linePart = finding.lineNumber.map { "line \($0)" } ?? "structured key"
                        return "\(finding.keyOrPattern) (\(linePart): \(finding.maskedPreview))"
                    }.joined(separator: ", ")
                    let suffix = detected.count > 3 ? " (+\(detected.count - 3) more)" : ""
                    let msg = SecretRedactor.redactInlineSecrets(
                        "Detected \(detected.count) hardcoded secret(s) in '\(entry.relativePath)': \(details)\(suffix)."
                    )
                    findings.append(HarnessFinding(
                        severity: .critical,
                        category: .security,
                        title: "Hardcoded secret in \(entry.relativePath)",
                        message: msg,
                        targetRelativePath: entry.relativePath,
                        remediation: "Replace hardcoded credential literals with ${ENV_VAR} placeholders or move secrets to an ignored local .env file.",
                        autoFixKind: .openGoalImprovement
                    ))
                }
            }
        }

        // Also check embedded MCP servers (e.g. ~/.claude.json project-scoped mcpServers)
        for mcp in project.mcpServers {
            for key in mcp.env.keys.sorted() {
                guard let val = mcp.env[key] else { continue }
                if !SecretRedactor.isPlaceholderOrEnvReference(val)
                    && (SecretRedactor.looksLikeSecretValue(val) || SecretRedactor.isSensitiveKey(key)) {
                    let masked = SecretRedactor.maskPreview(val)
                    let relPath = relativePath(from: mcp.sourcePath, projectURL: projectURL)
                    if let relPath, alreadyFlaggedSecretPaths.contains(relPath) {
                        continue
                    }
                    let targetRel = relPath ?? mcp.sourcePath
                    if alreadyFlaggedSecretPaths.insert("\(targetRel)::\(mcp.name)::\(key)").inserted {
                        findings.append(HarnessFinding(
                            severity: .critical,
                            category: .security,
                            title: "Hardcoded MCP secret in \(mcp.name)",
                            message: "MCP server '\(mcp.name)' has non-placeholder env value for '\(key)' (\(masked)).",
                            targetRelativePath: relPath,
                            remediation: "Reference an environment variable like ${\(key)} instead of embedding the literal secret."
                        ))
                    }
                }
            }
        }

        // 2. Overly permissive settings overrides
        for item in project.items where item.kind == .settings {
            guard let parsed = item.parsedValue else { continue }
            if item.toolId == "codex" {
                if let approval = parsed.value(atKeyPath: "approval_policy")?.stringValue?.lowercased(),
                   approval == "never" {
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .security,
                        title: "Permissive Codex approval_policy = \"never\"",
                        message: "'\(item.relativePath)' disables command approval prompts (approval_policy = \"never\").",
                        targetRelativePath: item.relativePath,
                        remediation: "Set approval_policy = \"on-request\" or \"untrusted\" for safer project execution.",
                        autoFixKind: .openGoalImprovement
                    ))
                }
                if let sandbox = parsed.value(atKeyPath: "sandbox_mode")?.stringValue?.lowercased(),
                   sandbox == "danger-full-access" {
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .security,
                        title: "Unsafe Codex sandbox_mode = \"danger-full-access\"",
                        message: "'\(item.relativePath)' sets sandbox_mode to \"danger-full-access\", granting unrestricted filesystem/network access.",
                        targetRelativePath: item.relativePath,
                        remediation: "Prefer sandbox_mode = \"workspace-write\" unless full host access is strictly required.",
                        autoFixKind: .openGoalImprovement
                    ))
                }
            } else if item.toolId == "claude-code" {
                if let defaultMode = parsed.value(atKeyPath: "permissions.defaultMode")?.stringValue,
                   defaultMode == "bypassPermissions" {
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .security,
                        title: "Permissive Claude permissions.defaultMode",
                        message: "'\(item.relativePath)' sets permissions.defaultMode to \"bypassPermissions\".",
                        targetRelativePath: item.relativePath,
                        remediation: "Use \"default\" or \"acceptEdits\" with explicit allowlists instead of bypassing permissions."
                    ))
                }
            }
        }

        // 3. .gitignore hygiene when .git exists
        let gitURL = projectURL.appendingPathComponent(".git")
        if PathUtilities.entryExists(at: gitURL) {
            let gitIgnoreURL = projectURL.appendingPathComponent(".gitignore")
            var gitIgnoreLines: [String] = []
            if PathUtilities.entryExists(at: gitIgnoreURL),
               PathUtilities.isWithinDirectory(gitIgnoreURL, root: projectURL),
               !PathUtilities.inspectSymlink(at: gitIgnoreURL).isBroken,
               let content = try? PathUtilities.safeReadString(at: gitIgnoreURL) {
                gitIgnoreLines = content
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            }

            let localCandidates = ["CLAUDE.local.md", ".claude/settings.local.json"]
            for candidate in localCandidates {
                let candidateURL = projectURL.appendingPathComponent(candidate)
                if PathUtilities.entryExists(at: candidateURL) && !isIgnored(candidate, patterns: gitIgnoreLines) {
                    findings.append(HarnessFinding(
                        severity: .warning,
                        category: .security,
                        title: "Local harness file not in .gitignore: \(candidate)",
                        message: "'\(candidate)' exists in a Git repository but is not matched by .gitignore.",
                        targetRelativePath: candidate,
                        remediation: "Add '\(candidate)' to .gitignore to avoid committing local developer overrides.",
                        autoFixKind: .openGoalImprovement
                    ))
                }
            }

            if filesWithSecrets.contains(".mcp.json") && !isIgnored(".mcp.json", patterns: gitIgnoreLines) {
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .security,
                    title: "Secret-bearing .mcp.json not in .gitignore",
                    message: "'.mcp.json' contains secret values and is not listed in .gitignore.",
                    targetRelativePath: ".mcp.json",
                    remediation: "Replace hardcoded tokens with ${ENV_VAR} placeholders or add '.mcp.json' to .gitignore.",
                    autoFixKind: .openGoalImprovement
                ))
            }
        }
    }

    private func assessMCPAndHooks(
        project: DiscoveredProject,
        findings: inout [HarnessFinding]
    ) {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL

        for diag in project.diagnostics {
            switch diag.kind {
            case .brokenMCPCommand:
                let sev: HarnessAssessmentSeverity = diag.severity == .error ? .critical : .warning
                let rel = relativePath(from: diag.path, projectURL: projectURL)
                findings.append(HarnessFinding(
                    severity: sev,
                    category: .mcpAndHooks,
                    title: SecretRedactor.redactInlineSecrets(diag.title),
                    message: SecretRedactor.redactInlineSecrets(diag.detail),
                    targetRelativePath: rel,
                    remediation: "Verify the MCP server executable path, command name in PATH, or endpoint URL."
                ))
            case .brokenHookCommand:
                let rel = relativePath(from: diag.path, projectURL: projectURL)
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .mcpAndHooks,
                    title: SecretRedactor.redactInlineSecrets(diag.title),
                    message: SecretRedactor.redactInlineSecrets(diag.detail),
                    targetRelativePath: rel,
                    remediation: "Update the hook command to point to an existing script or executable."
                ))
            case .scopeConflict:
                let rel = relativePath(from: diag.path, projectURL: projectURL)
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .mcpAndHooks,
                    title: SecretRedactor.redactInlineSecrets(diag.title),
                    message: SecretRedactor.redactInlineSecrets(diag.detail),
                    targetRelativePath: rel,
                    remediation: "Align the project MCP definition with your user baseline or document the intentional project override."
                ))
            default:
                break
            }
        }

        // Duplicate differing MCP configs across project tools
        let byName = Dictionary(grouping: project.mcpServers) { $0.name.lowercased() }
        for (_, entries) in byName where entries.count > 1 {
            let distinctSignatures = Set(entries.map(\.comparisonSignature))
            if distinctSignatures.count > 1 {
                let serverName = entries[0].name
                let tools = Array(Set(entries.map(\.toolName))).sorted().joined(separator: ", ")
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .mcpAndHooks,
                    title: "Diverging project MCP config: \(serverName)",
                    message: "MCP server '\(serverName)' has differing configurations across \(tools) in this project.",
                    targetRelativePath: nil,
                    remediation: "Synchronize '\(serverName)' settings across project tool MCP configurations."
                ))
            }
        }
    }

    private func assessInstructions(
        project: DiscoveredProject,
        readableFiles: [(relativePath: String, item: ProjectConfigItem, text: String)],
        findings: inout [HarnessFinding]
    ) -> String {
        let instructionEntries = readableFiles.filter { $0.item.kind == .rules }

        if instructionEntries.isEmpty {
            findings.append(HarnessFinding(
                severity: .warning,
                category: .instructions,
                title: "No project instruction file found",
                message: "No CLAUDE.md, AGENTS.md, GEMINI.md, or tool rules file was found in '\(project.name)'.",
                targetRelativePath: nil,
                remediation: "Create AGENTS.md and/or CLAUDE.md with project goals, architecture, and verification commands.",
                autoFixKind: .openGoalImprovement
            ))
            return ""
        }

        var combinedParts: [String] = []
        var topLevelDocs: [(relativePath: String, text: String, isSymlink: Bool)] = []

        for entry in instructionEntries {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            combinedParts.append(entry.text)

            if trimmed.count < 20 {
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .instructions,
                    title: "Stub or empty instruction file: \(entry.relativePath)",
                    message: "'\(entry.relativePath)' has fewer than 20 characters and provides little guidance.",
                    targetRelativePath: entry.relativePath,
                    remediation: "Populate '\(entry.relativePath)' with build/test commands and project constraints.",
                    autoFixKind: .openGoalImprovement
                ))
            }

            let estTokens = InstructionAnalyzer.estimateTokenCount(for: entry.text)
            if estTokens > 4_000 {
                let sev: HarnessAssessmentSeverity = estTokens > 8_000 ? .warning : .info
                findings.append(HarnessFinding(
                    severity: sev,
                    category: .instructions,
                    title: "Large instruction file: \(entry.relativePath) (~\(estTokens) tokens)",
                    message: "'\(entry.relativePath)' is estimated at \(estTokens) tokens, which can bloat agent context.",
                    targetRelativePath: entry.relativePath,
                    remediation: "Trim verbose examples or move specialized guidance into scoped .claude/rules/ or skill files."
                ))
            }

            let topLevelNames: Set<String> = [
                "CLAUDE.md", "AGENTS.md", "GEMINI.md", ".cursorrules",
                ".windsurfrules", "CONVENTIONS.md", ".clinerules", ".github/copilot-instructions.md"
            ]
            if topLevelNames.contains(entry.relativePath) {
                topLevelDocs.append((entry.relativePath, entry.text, entry.item.symlinkInfo.isSymlink))
            }
        }

        // Check overlapping / diverging top-level instruction files
        let nonSymlinkTopLevel = topLevelDocs.filter { !$0.isSymlink }
        if nonSymlinkTopLevel.count >= 2 {
            let normalizedContents = Set(nonSymlinkTopLevel.map {
                $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            })
            let hasCrossReference = nonSymlinkTopLevel.contains { doc in
                let lower = doc.text.lowercased()
                return nonSymlinkTopLevel.contains { other in
                    other.relativePath != doc.relativePath && lower.contains(other.relativePath.lowercased())
                }
            }
            if normalizedContents.count > 1 && !hasCrossReference {
                let names = nonSymlinkTopLevel.map(\.relativePath).sorted().joined(separator: ", ")
                findings.append(HarnessFinding(
                    severity: .info,
                    category: .instructions,
                    title: "Multiple separate instruction files may diverge",
                    message: "Found independent instruction files (\(names)) without a symlink or cross-reference.",
                    targetRelativePath: nonSymlinkTopLevel.first?.relativePath,
                    remediation: "Consolidate shared rules in AGENTS.md and reference it from CLAUDE.md or symlink shared instructions."
                ))
            }
        }

        return combinedParts.joined(separator: "\n\n")
    }

    private func assessCoverage(
        project: DiscoveredProject,
        projectURL: URL,
        userScan: ScanResult,
        findings: inout [HarnessFinding]
    ) {
        let projectCapableIds: Set<String> = [
            "claude-code", "codex", "gemini-cli", "cursor", "windsurf",
            "github-copilot", "vscode-mcp", "kiro", "roo-code", "cline",
            "aider", "opencode", "continue", "amp", "zed-ai"
        ]
        let installedRelevant = userScan.installedTools
            .map(\.id)
            .filter { projectCapableIds.contains($0) }

        let projectTools = Set(project.detectedToolIds)
        let hasSharedAgentsDoc = project.items.contains { $0.relativePath == "AGENTS.md" && !$0.componentStatus.isError }
        if installedRelevant.count >= 2 && projectTools.count <= 1 && !hasSharedAgentsDoc {
            let missing = installedRelevant.filter { !projectTools.contains($0) }.sorted()
            findings.append(HarnessFinding(
                severity: .info,
                category: .coverage,
                title: "Limited multi-tool harness coverage",
                message: "You have \(installedRelevant.count) project-capable AI tools installed, but this project only configures \(projectTools.isEmpty ? "none" : projectTools.sorted().joined(separator: ", ")).",
                targetRelativePath: nil,
                remediation: "Add AGENTS.md or tool-specific configs for \(missing.prefix(3).joined(separator: ", ")) so all installed tools share project guidance.",
                autoFixKind: .openGoalImprovement
            ))
        }

        // Duplicate local skill copies matching ~/.agents/skills/*
        let globalAgentsSkillsDir = homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true)
        let fm = FileManager.default
        let globalSkillNames = Set((try? fm.contentsOfDirectory(atPath: globalAgentsSkillsDir.path))?.filter { $0 != ".DS_Store" } ?? [])
        if !globalSkillNames.isEmpty {
            let skillDirs = [".claude/skills", ".codex/skills", ".cursor/skills"]
            for relDir in skillDirs {
                let dirURL = projectURL.appendingPathComponent(relDir, isDirectory: true)
                guard PathUtilities.isDirectory(at: dirURL),
                      let entries = try? fm.contentsOfDirectory(atPath: dirURL.path) else {
                    continue
                }
                for name in entries where name != ".DS_Store" && globalSkillNames.contains(name) {
                    let entryURL = dirURL.appendingPathComponent(name)
                    let sym = PathUtilities.inspectSymlink(at: entryURL)
                    if !sym.isSymlink {
                        let relPath = "\(relDir)/\(name)"
                        findings.append(HarnessFinding(
                            severity: .info,
                            category: .coverage,
                            title: "Duplicate local skill matches ~/.agents/skills: \(name)",
                            message: "'\(relPath)' is a local copy of global shared skill '\(name)'.",
                            targetRelativePath: relPath,
                            remediation: "Consider symlinking to ~/.agents/skills/\(name) if no project-specific divergence is needed."
                        ))
                    }
                }
            }
        }
    }

    private func assessGoalAlignment(
        projectURL: URL,
        combinedInstructionText: String,
        goalProfile: ProjectGoalProfile?,
        findings: inout [HarnessFinding]
    ) {
        let lowerInstructions = combinedInstructionText.lowercased()

        // 1. Recognizable build/test manifest check
        let manifestChecks: [(file: String, label: String, expectedTerms: [String])] = [
            ("Package.swift", "Swift Package", ["swift test", "swift build"]),
            ("package.json", "Node / JavaScript", ["npm test", "npm run", "pnpm ", "bun ", "yarn "]),
            ("pyproject.toml", "Python", ["pytest", "ruff", "mypy", "uv ", "poetry ", "python -m"]),
            ("Cargo.toml", "Rust", ["cargo test", "cargo check", "cargo clippy"]),
            ("go.mod", "Go", ["go test", "go vet", "go build"])
        ]

        var detectedManifests: [(file: String, label: String, expectedTerms: [String])] = []
        for check in manifestChecks {
            let url = projectURL.appendingPathComponent(check.file)
            if PathUtilities.entryExists(at: url) {
                detectedManifests.append(check)
            }
        }

        for manifest in detectedManifests {
            let mentionsVerification = manifest.expectedTerms.contains { lowerInstructions.contains($0) }
            if !mentionsVerification {
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .goalAlignment,
                    title: "Instructions omit \(manifest.label) verification commands",
                    message: "Project has '\(manifest.file)', but instruction files do not document how to build/test (e.g. \(manifest.expectedTerms.prefix(2).joined(separator: ", "))).",
                    targetRelativePath: manifest.file,
                    remediation: "Document the project's build and test commands in AGENTS.md or CLAUDE.md.",
                    autoFixKind: .openGoalImprovement
                ))
            }
        }

        // 2. User/inferred goal profile verification commands & constraints
        if let goalProfile {
            let missingCommands = goalProfile.verificationCommands.filter { cmd in
                let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && !lowerInstructions.contains(trimmed.lowercased())
            }
            if !missingCommands.isEmpty {
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .goalAlignment,
                    title: "Goal verification commands missing from instructions",
                    message: "Project goal profile specifies verification command(s) not present in instructions: \(missingCommands.joined(separator: ", ")).",
                    targetRelativePath: nil,
                    remediation: "Run Goal-Aligned Improvement to sync verification commands into project instructions.",
                    autoFixKind: .openGoalImprovement
                ))
            }

            let missingConstraints = goalProfile.constraints.filter { constraint in
                let trimmed = constraint.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && !lowerInstructions.contains(trimmed.lowercased())
            }
            if !missingConstraints.isEmpty {
                findings.append(HarnessFinding(
                    severity: .warning,
                    category: .goalAlignment,
                    title: "Project goal constraints missing from instructions",
                    message: "\(missingConstraints.count) stated constraint(s) in the project goal profile are not reflected in project instructions.",
                    targetRelativePath: nil,
                    remediation: "Run Goal-Aligned Improvement to embed project constraints into AGENTS.md / CLAUDE.md.",
                    autoFixKind: .openGoalImprovement
                ))
            }
        }
    }

    // MARK: - Scoring & Helpers

    private func computeCategoryScores(from findings: [HarnessFinding]) -> [HarnessCategoryScore] {
        HarnessAssessmentCategory.allCases.map { category in
            let catFindings = findings.filter { $0.category == category }
            let penalty = catFindings.reduce(0) { $0 + $1.severity.penaltyPoints }
            let score = max(0, min(100, 100 - penalty))
            let summary: String
            if catFindings.isEmpty {
                summary = "No issues detected"
            } else {
                let crit = catFindings.filter { $0.severity == .critical }.count
                let warn = catFindings.filter { $0.severity == .warning }.count
                let info = catFindings.filter { $0.severity == .info }.count
                var parts: [String] = []
                if crit > 0 { parts.append("\(crit) critical") }
                if warn > 0 { parts.append("\(warn) warning") }
                if info > 0 { parts.append("\(info) info") }
                summary = parts.joined(separator: ", ")
            }
            return HarnessCategoryScore(
                category: category,
                score: score,
                weight: category.weight,
                findingCount: catFindings.count,
                summary: summary
            )
        }
    }

    private func computeOverallScore(from categoryScores: [HarnessCategoryScore]) -> Int {
        let weighted = categoryScores.reduce(0.0) { acc, item in
            acc + (Double(item.score) * item.weight)
        }
        return max(0, min(100, Int(weighted.rounded())))
    }

    private func sortedFindings(_ findings: [HarnessFinding]) -> [HarnessFinding] {
        findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity < rhs.severity
            }
            if lhs.category.rawValue != rhs.category.rawValue {
                return lhs.category.rawValue < rhs.category.rawValue
            }
            return lhs.title.lowercased() < rhs.title.lowercased()
        }
    }

    private func buildSummary(
        projectName: String,
        healthStatus: HarnessHealthStatus,
        overallScore: Int,
        findings: [HarnessFinding]
    ) -> String {
        let crit = findings.filter { $0.severity == .critical }.count
        let warn = findings.filter { $0.severity == .warning }.count
        let info = findings.filter { $0.severity == .info }.count

        switch healthStatus {
        case .empty:
            return "\(projectName) has no project-level AI harness files yet (\(warn) warning(s), \(info) suggestion(s) to get started)."
        case .healthy:
            return "\(projectName) harness is healthy (\(overallScore)/100) with \(findings.count) minor note(s)."
        case .needsAttention:
            return "\(projectName) harness needs attention (\(overallScore)/100): \(warn) warning(s), \(info) info."
        case .critical:
            return "\(projectName) harness has critical issues (\(overallScore)/100): \(crit) critical, \(warn) warning(s)."
        }
    }

    private func relativePath(from rawPath: String?, projectURL: URL) -> String? {
        guard let rawPath, !rawPath.isEmpty else { return nil }
        if !rawPath.hasPrefix("/") && !rawPath.hasPrefix("~/") {
            return rawPath
        }
        let expanded = PathUtilities.expandTilde(rawPath, homeDirectory: homeDirectory).standardizedFileURL.path
        let rootPath = projectURL.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if expanded.hasPrefix(prefix) {
            return String(expanded.dropFirst(prefix.count))
        }
        return nil
    }

    private func isIgnored(_ relativePath: String, patterns: [String]) -> Bool {
        let fileName = URL(fileURLWithPath: relativePath).lastPathComponent
        for rawPattern in patterns {
            let pattern = rawPattern.hasPrefix("/") ? String(rawPattern.dropFirst()) : rawPattern
            if pattern == relativePath || pattern == fileName {
                return true
            }
            if pattern.hasSuffix("/") && relativePath.hasPrefix(pattern) {
                return true
            }
            if PathUtilities.matchesPattern(relativePath, pattern: pattern, caseInsensitive: false)
                || PathUtilities.matchesPattern(fileName, pattern: pattern, caseInsensitive: false) {
                return true
            }
        }
        return false
    }
}
