import Foundation

/// Pure, Sendable MCP (Model Context Protocol) JSON-RPC 2.0 server and CLI query engine for AIEnv.
public final class AIEnvMCPServer: Sendable {
    public let rulesetManager: RulesetManager
    public let scanner: ScannerService
    public let snapshotService: SnapshotService
    public let backupRoot: URL
    public let projectRegistry: ProjectRegistryService
    public let projectScanner: ProjectScopeScanner
    public let harnessAssessor: HarnessAssessmentService
    public let harnessImprover: HarnessImprovementService
    public let goalInferenceService: HarnessGoalInferenceService

    private static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public init(
        rulesetManager: RulesetManager = RulesetManager(),
        scanner: ScannerService = ScannerService(),
        snapshotService: SnapshotService = SnapshotService(),
        backupRoot: URL = SnapshotService.defaultBackupRoot,
        projectRegistry: ProjectRegistryService? = nil,
        projectScanner: ProjectScopeScanner? = nil,
        harnessAssessor: HarnessAssessmentService? = nil,
        harnessImprover: HarnessImprovementService? = nil
    ) {
        self.rulesetManager = rulesetManager
        self.scanner = scanner
        self.snapshotService = snapshotService
        self.backupRoot = backupRoot
        self.projectRegistry = projectRegistry ?? ProjectRegistryService(homeDirectory: scanner.homeDirectory)
        self.projectScanner = projectScanner ?? ProjectScopeScanner(homeDirectory: scanner.homeDirectory)
        self.harnessAssessor = harnessAssessor ?? HarnessAssessmentService(homeDirectory: scanner.homeDirectory)
        self.harnessImprover = harnessImprover ?? HarnessImprovementService(homeDirectory: scanner.homeDirectory)
        self.goalInferenceService = HarnessGoalInferenceService()
    }

    // MARK: - JSON-RPC 2.0 Dispatch

    /// Processes a single JSON-RPC 2.0 line and returns a single-line JSON-RPC response (or `nil` for notifications).
    public func handleRequestLine(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let request = try? JSONCodec.parse(trimmed),
              let reqObj = request.objectValue else {
            return encodeJSONLine(errorResponse(id: .null, code: -32700, message: "Parse error: invalid JSON"))
        }

        let id = reqObj["id"]
        let isNotification = (id == nil)
        guard let method = reqObj["method"]?.stringValue else {
            if isNotification { return nil }
            return encodeJSONLine(errorResponse(id: id ?? .null, code: -32600, message: "Invalid Request: missing method"))
        }

        if isNotification {
            // Notifications (such as notifications/initialized) must not receive a response.
            return nil
        }

        let requestId = id ?? .null
        let params = reqObj["params"] ?? .object([:])

        let response: ConfigValue
        switch method {
        case "initialize":
            response = handleInitialize(id: requestId, params: params)
        case "ping":
            response = successResponse(id: requestId, result: .object([:]))
        case "tools/list":
            response = successResponse(id: requestId, result: .object(["tools": toolDefinitions()]))
        case "tools/call":
            response = handleToolCall(id: requestId, params: params)
        case "resources/list":
            response = successResponse(id: requestId, result: .object(["resources": resourceDefinitions()]))
        case "resources/read":
            response = handleResourceRead(id: requestId, params: params)
        default:
            response = errorResponse(id: requestId, code: -32601, message: "Method not found: \(method)")
        }

        return encodeJSONLine(response)
    }

    // MARK: - CLI Fallback Execution

    public func executeCLI(arguments: [String]) -> (exitCode: Int32, output: String) {
        guard let subcommand = arguments.first else {
            return (1, cliUsageText())
        }
        let rest = Array(arguments.dropFirst())

        do {
            let payload: ConfigValue
            switch subcommand {
            case "overview":
                payload = try buildOverviewPayload()
            case "compare":
                let onlyDiff = rest.contains("--only-diff") || rest.contains("--only-differences")
                let scope = parseOption("--scope", in: rest) ?? "all"
                payload = try buildComparePayload(scope: scope, onlyDifferences: onlyDiff)
            case "tool":
                guard let toolId = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return (1, "Missing <toolId>. Usage: ai-env-mcp --cli tool <toolId> [--item <itemId>] [--include-volatile]")
                }
                let itemId = parseOption("--item", in: rest)
                let includeVolatile = rest.contains("--include-volatile")
                payload = try buildToolConfigPayload(toolId: toolId, itemId: itemId, includeVolatile: includeVolatile)
            case "mcp":
                let onlyDrift = rest.contains("--only-diff") || rest.contains("--only-drift")
                payload = try buildMCPListPayload(onlyDrift: onlyDrift)
            case "snapshots":
                payload = buildSnapshotsPayload()
            case "instructions":
                payload = try buildInstructionAuditPayload()
            case "diff":
                guard let snapId = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return (1, "Missing <snapshotId>. Usage: ai-env-mcp --cli diff <snapshotId>")
                }
                let onlyChanged = !rest.contains("--all")
                payload = try buildDiffSnapshotPayload(snapshotId: snapId, onlyChanged: onlyChanged)
            case "projects":
                payload = try buildProjectsListPayload()
            case "project":
                guard let projectPath = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return (1, "Missing <path>. Usage: ai-env-mcp --cli project <path>")
                }
                payload = try buildProjectHarnessPayload(projectPath: projectPath)
            case "assess-project":
                guard let projectPath = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return (1, "Missing <path>. Usage: ai-env-mcp --cli assess-project <path>")
                }
                payload = try buildAssessProjectPayload(projectPath: projectPath)
            case "improve-project":
                guard let projectPath = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return (1, "Missing <path>. Usage: ai-env-mcp --cli improve-project <path> [--apply]")
                }
                let apply = rest.contains("--apply")
                let goalSummary = parseOption("--goal", in: rest)
                payload = try buildImproveProjectPayload(projectPath: projectPath, apply: apply, goalSummary: goalSummary)
            case "help", "--help", "-h":
                return (0, cliUsageText())
            default:
                return (1, "Unknown subcommand '\(subcommand)'.\n\n\(cliUsageText())")
            }

            let pretty = try JSONCodec.encodeString(payload, prettyPrinted: true)
            return (0, pretty)
        } catch {
            return (1, "Error: \(error.localizedDescription)")
        }
    }

    private func parseOption(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private func cliUsageText() -> String {
        """
        ai-env-mcp --cli <subcommand> [options]

        Subcommands:
          overview                                 Summary of detected tools, MCP count, diagnostics, latest backup
          compare [--scope all|settings|mcp|assets] [--only-diff]
                                                   Compare settings, MCP drift, and skills/rules across providers
          tool <toolId> [--item <id>] [--include-volatile]
                                                   Inspect a specific tool's redacted settings and items
          mcp [--only-diff]                        List all MCP servers with drift status and env key names
          instructions                             Audit global instruction files (CLAUDE.md, AGENTS.md, GEMINI.md) and detected CLIs
          snapshots                                List available backup snapshots
          diff <snapshotId> [--all]                Compare a snapshot against current local configuration
          projects                                 List discovered and registered projects with harness summaries
          project <path>                           Inspect a project's applied harness structure (redacted)
          assess-project <path>                    Assess a project's harness health, security, and goal alignment
          improve-project <path> [--apply]         Preview (or apply with rollback backup) goal-aligned improvements
        """
    }

    // MARK: - MCP Protocol Handlers

    private func handleInitialize(id: ConfigValue, params: ConfigValue) -> ConfigValue {
        let requested = params.value(atKeyPath: "protocolVersion")?.stringValue
        let negotiated = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? "2024-11-05"

        return successResponse(id: id, result: .object([
            "protocolVersion": .string(negotiated),
            "capabilities": .object([
                "tools": .object(["listChanged": .bool(false)]),
                "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)])
            ]),
            "serverInfo": .object([
                "name": .string("ai-env"),
                "version": .string("1.0.0")
            ]),
            "instructions": .string("Use AIEnv tools to inspect fragmented local AI settings, compare cross-provider drift (settings, MCP, skills), diagnose broken links or syntax errors, and create/diff safe snapshots. Secrets and auth files are automatically redacted.")
        ]))
    }

    private func handleToolCall(id: ConfigValue, params: ConfigValue) -> ConfigValue {
        guard let name = params.value(atKeyPath: "name")?.stringValue else {
            return errorResponse(id: id, code: -32602, message: "Missing tool name")
        }
        let args = params.value(atKeyPath: "arguments")?.objectValue ?? [:]

        do {
            let payload: ConfigValue
            switch name {
            case "aienv_overview":
                payload = try buildOverviewPayload()

            case "aienv_compare_providers":
                let scope = args["scope"]?.stringValue ?? "all"
                let onlyDiff = args["onlyDifferences"]?.boolValue ?? false
                payload = try buildComparePayload(scope: scope, onlyDifferences: onlyDiff)

            case "aienv_get_tool_config":
                guard let toolId = args["toolId"]?.stringValue, !toolId.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'toolId'.")
                }
                let itemId = args["itemId"]?.stringValue
                let includeVolatile = args["includeVolatile"]?.boolValue ?? false
                payload = try buildToolConfigPayload(toolId: toolId, itemId: itemId, includeVolatile: includeVolatile)

            case "aienv_list_mcp_servers":
                let onlyDrift = args["onlyDrift"]?.boolValue ?? false
                payload = try buildMCPListPayload(onlyDrift: onlyDrift)

            case "aienv_list_snapshots":
                payload = buildSnapshotsPayload()

            case "aienv_create_snapshot":
                guard let label = args["label"]?.stringValue, !label.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'label'.")
                }
                let modeRaw = args["secretMode"]?.stringValue ?? "redacted"
                let mode = SecretMode(rawValue: modeRaw) ?? .redacted
                let toolIds = args["toolIds"]?.arrayValue?.compactMap(\.stringValue)
                payload = try buildCreateSnapshotPayload(label: label, secretMode: mode, toolIds: toolIds)

            case "aienv_diff_snapshot":
                guard let snapshotId = args["snapshotId"]?.stringValue, !snapshotId.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'snapshotId'.")
                }
                let onlyChanged = args["onlyChanged"]?.boolValue ?? true
                payload = try buildDiffSnapshotPayload(snapshotId: snapshotId, onlyChanged: onlyChanged)

            case "aienv_instruction_audit":
                payload = try buildInstructionAuditPayload()

            case "aienv_list_projects":
                payload = try buildProjectsListPayload()

            case "aienv_get_project_harness":
                guard let projectPath = args["projectPath"]?.stringValue, !projectPath.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'projectPath'.")
                }
                payload = try buildProjectHarnessPayload(projectPath: projectPath)

            case "aienv_assess_project":
                guard let projectPath = args["projectPath"]?.stringValue, !projectPath.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'projectPath'.")
                }
                payload = try buildAssessProjectPayload(projectPath: projectPath)

            case "aienv_improve_project":
                guard let projectPath = args["projectPath"]?.stringValue, !projectPath.isEmpty else {
                    return toolCallError(id: id, message: "Missing required argument 'projectPath'.")
                }
                let apply = args["apply"]?.boolValue ?? false
                let goalSummary = args["goalSummary"]?.stringValue
                payload = try buildImproveProjectPayload(projectPath: projectPath, apply: apply, goalSummary: goalSummary)

            default:
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }

            let text = try JSONCodec.encodeString(payload, prettyPrinted: true)
            return successResponse(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(text)
                    ])
                ]),
                "isError": .bool(false)
            ]))
        } catch {
            return toolCallError(id: id, message: error.localizedDescription)
        }
    }

    private func handleResourceRead(id: ConfigValue, params: ConfigValue) -> ConfigValue {
        guard let uri = params.value(atKeyPath: "uri")?.stringValue else {
            return errorResponse(id: id, code: -32602, message: "Missing resource uri")
        }

        do {
            let payload: ConfigValue
            switch uri {
            case "aienv://overview":
                payload = try buildOverviewPayload()
            case "aienv://compare/settings":
                payload = try buildComparePayload(scope: "settings", onlyDifferences: false)
            case "aienv://compare/mcp":
                payload = try buildComparePayload(scope: "mcp", onlyDifferences: false)
            case "aienv://compare/assets":
                payload = try buildComparePayload(scope: "assets", onlyDifferences: false)
            case "aienv://instructions":
                payload = try buildInstructionAuditPayload()
            case "aienv://projects":
                payload = try buildProjectsListPayload()
            case "aienv://ruleset":
                let effective = try rulesetManager.loadEffectiveRuleset()
                payload = .object([
                    "activeVersion": .string(effective.activeVersion),
                    "bundledVersion": .string(effective.bundledVersion),
                    "source": .string(effective.sourceDescription),
                    "toolCount": .int(Int64(effective.tools.count)),
                    "tools": .array(effective.tools.map { tool in
                        .object([
                            "id": .string(tool.id),
                            "name": .string(tool.name),
                            "provider": .string(tool.provider),
                            "category": .string(tool.category.rawValue),
                            "enabled": .bool(tool.enabled),
                            "detectPaths": .array(tool.detectPaths.map(ConfigValue.string))
                        ])
                    })
                ])
            default:
                return errorResponse(id: id, code: -32602, message: "Resource not found: \(uri)")
            }

            let text = try JSONCodec.encodeString(payload, prettyPrinted: true)
            return successResponse(id: id, result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("application/json"),
                        "text": .string(text)
                    ])
                ])
            ]))
        } catch {
            return errorResponse(id: id, code: -32603, message: error.localizedDescription)
        }
    }

    // MARK: - Domain Query Builders

    public func buildOverviewPayload() throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        let snapshots = snapshotService.listSnapshots(in: backupRoot)

        let installedSummaries: [ConfigValue] = scan.installedTools.map { tool in
            .object([
                "id": .string(tool.id),
                "name": .string(tool.rule.name),
                "provider": .string(tool.rule.provider),
                "category": .string(tool.rule.category.rawValue),
                "existingItemCount": .int(Int64(tool.existingItemCount)),
                "errorCount": .int(Int64(tool.errorCount)),
                "detectedPaths": .array(tool.detectedPaths.map(ConfigValue.string))
            ])
        }

        let diagnosticValues: [ConfigValue] = scan.diagnostics.map { issue in
            var obj: [String: ConfigValue] = [
                "severity": .string(issue.severity.rawValue),
                "toolId": .string(issue.toolId),
                "toolName": .string(issue.toolName),
                "title": .string(SecretRedactor.redactInlineSecrets(issue.title)),
                "detail": .string(SecretRedactor.redactInlineSecrets(issue.detail))
            ]
            if let path = issue.path { obj["path"] = .string(SecretRedactor.redactInlineSecrets(path)) }
            return .object(obj)
        }

        let latestSnap: ConfigValue = snapshots.first.map { snap in
            .object([
                "id": .string(snap.id),
                "label": .string(snap.manifest.label),
                "createdAt": .string(ISO8601DateFormatter().string(from: snap.manifest.createdAt)),
                "secretMode": .string(snap.manifest.secretMode.rawValue),
                "entryCount": .int(Int64(snap.manifest.entries.count))
            ])
        } ?? .null

        return .object([
            "rulesetVersion": .string(effective.activeVersion),
            "totalToolsInRuleset": .int(Int64(scan.tools.count)),
            "detectedToolCount": .int(Int64(scan.installedTools.count)),
            "uniqueMCPServerCount": .int(Int64(Set(scan.mcpServers.map(\.name)).count)),
            "totalMCPRegistrations": .int(Int64(scan.mcpServers.count)),
            "skillAndRuleCount": .int(Int64(scan.totalSkillAndRuleEntries)),
            "diagnosticCount": .int(Int64(scan.diagnostics.count)),
            "snapshotCount": .int(Int64(snapshots.count)),
            "latestSnapshot": latestSnap,
            "installedTools": .array(installedSummaries),
            "diagnostics": .array(diagnosticValues)
        ])
    }

    public func buildComparePayload(scope: String, onlyDifferences: Bool) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        let includeAll = (scope == "all")
        var result: [String: ConfigValue] = [
            "scope": .string(scope),
            "onlyDifferences": .bool(onlyDifferences)
        ]

        if includeAll || scope == "settings" {
            let matrix = CrossProviderComparator.buildSettingsMatrix(from: scan)
            let rows = onlyDifferences ? matrix.rows.filter(\.hasDifference) : matrix.rows
            result["settings"] = .object([
                "tools": .array(matrix.columns.map { .string($0.id) }),
                "rows": .array(rows.map { row in
                    .object([
                        "id": .string(row.id),
                        "label": .string(row.label),
                        "hasDifference": .bool(row.hasDifference),
                        "valuesByToolId": .object(row.valuesByToolId.mapValues { .string(SecretRedactor.redactInlineSecrets($0)) })
                    ])
                })
            ])
        }

        if includeAll || scope == "mcp" {
            let matrix = CrossProviderComparator.buildMCPMatrix(from: scan)
            let rows = onlyDifferences ? matrix.rows.filter(\.hasDrift) : matrix.rows
            result["mcp"] = .object([
                "tools": .array(matrix.columns.map { .string($0.id) }),
                "rows": .array(rows.map { row in
                    var cellsObj: [String: ConfigValue] = [:]
                    for (toolId, state) in row.cellsByToolId {
                        switch state {
                        case let .present(entry):
                            cellsObj[toolId] = .object([
                                "status": .string("present"),
                                "transport": .string(entry.transport),
                                "summary": .string(SecretRedactor.redactInlineSecrets(entry.command ?? entry.url ?? entry.transport))
                            ])
                        case let .disabled(entry):
                            cellsObj[toolId] = .object([
                                "status": .string("disabled"),
                                "transport": .string(entry.transport)
                            ])
                        case .missing:
                            cellsObj[toolId] = .object(["status": .string("missing")])
                        }
                    }
                    return .object([
                        "serverName": .string(row.serverName),
                        "hasDrift": .bool(row.hasDrift),
                        "hasConfigConflict": .bool(row.hasConfigConflict),
                        "isPartialCoverage": .bool(row.isPartialCoverage),
                        "cellsByToolId": .object(cellsObj)
                    ])
                })
            ])
        }

        if includeAll || scope == "assets" {
            let matrix = CrossProviderComparator.buildAssetMatrix(from: scan)
            let rows = onlyDifferences ? matrix.rows.filter(\.hasDrift) : matrix.rows
            result["assets"] = .object([
                "tools": .array(matrix.columns.map { .string($0.id) }),
                "rows": .array(rows.map { row in
                    var cellsObj: [String: ConfigValue] = [:]
                    for (toolId, state) in row.cellsByToolId {
                        switch state {
                        case let .linked(target):
                            cellsObj[toolId] = .object(["status": .string("symlink"), "target": .string(target)])
                        case .localCopy:
                            cellsObj[toolId] = .object(["status": .string("local")])
                        case let .brokenLink(target):
                            cellsObj[toolId] = .object(["status": .string("broken_symlink"), "target": .string(target)])
                        case .missing:
                            cellsObj[toolId] = .object(["status": .string("missing")])
                        }
                    }
                    return .object([
                        "assetName": .string(row.assetName),
                        "kind": .string(row.kind.rawValue),
                        "hasDrift": .bool(row.hasDrift),
                        "cellsByToolId": .object(cellsObj)
                    ])
                })
            ])
        }

        return .object(result)
    }

    public func buildToolConfigPayload(
        toolId: String,
        itemId: String?,
        includeVolatile: Bool
    ) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        guard let tool = scan.tools.first(where: { $0.id == toolId }) else {
            let available = scan.tools.map(\.id).joined(separator: ", ")
            throw NSError(domain: "AIEnvMCP", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Tool '\(toolId)' not found. Available: \(available)"
            ])
        }

        let targetItems = itemId.map { id in tool.items.filter { $0.rule.id == id } } ?? tool.items
        let itemValues: [ConfigValue] = targetItems.map { item in
            var obj: [String: ConfigValue] = [
                "id": .string(item.rule.id),
                "label": .string(item.rule.label),
                "path": .string(item.rule.path),
                "kind": .string(item.rule.kind.rawValue),
                "format": .string(item.rule.format.rawValue),
                "exists": .bool(item.exists),
                "isDirectory": .bool(item.isDirectory),
                "isSymlink": .bool(item.symlinkInfo.isSymlink)
            ]
            if let target = item.symlinkInfo.target {
                obj["symlinkTarget"] = .string(SecretRedactor.redactInlineSecrets(target))
                obj["isBrokenSymlink"] = .bool(item.symlinkInfo.isBroken)
            }
            if let parseError = item.parseError {
                obj["parseError"] = .string(SecretRedactor.redactInlineSecrets(parseError))
            }

            let isAuth = (item.rule.kind == .auth)
                || tool.rule.secretRules.sensitiveFileKinds.contains(item.rule.kind)

            if isAuth {
                obj["redactedNotice"] = .string("Auth credential items are blocked from LLM inspection.")
                return .object(obj)
            }

            if item.isDirectory {
                obj["children"] = .array(item.children.map { child in
                    var childObj: [String: ConfigValue] = [
                        "name": .string(child.name),
                        "isDirectory": .bool(child.isDirectory),
                        "isSymlink": .bool(child.symlinkInfo.isSymlink)
                    ]
                    if let t = child.symlinkInfo.target {
                        childObj["symlinkTarget"] = .string(t)
                        childObj["isBroken"] = .bool(child.symlinkInfo.isBroken)
                    }
                    return .object(childObj)
                })
            } else if item.exists, let parsed = item.parsedValue {
                let filtered = filterVolatileKeys(in: parsed, volatilePatterns: includeVolatile ? [] : item.rule.volatileKeys)
                let (redacted, redactedPaths) = SecretRedactor.redact(
                    filtered,
                    extraKeyPatterns: tool.rule.secretRules.sensitiveKeyPatterns
                )
                obj["config"] = redacted
                if !redactedPaths.isEmpty {
                    obj["redactedKeyCount"] = .int(Int64(redactedPaths.count))
                }
            } else if item.exists, item.rule.format == .markdown || item.rule.format == .text || item.rule.format == .yaml {
                if let text = try? PathUtilities.safeReadString(at: item.resolvedURL) {
                    let maxChars = 16_000
                    let truncated = text.count > maxChars
                    let snippet = truncated ? String(text.prefix(maxChars)) + "\n... [truncated]" : text
                    obj["text"] = .string(SecretRedactor.redactInlineSecrets(snippet))
                    obj["truncated"] = .bool(truncated)
                }
            }

            return .object(obj)
        }

        return .object([
            "id": .string(tool.id),
            "name": .string(tool.rule.name),
            "provider": .string(tool.rule.provider),
            "category": .string(tool.rule.category.rawValue),
            "isInstalled": .bool(tool.isInstalled),
            "detectedPaths": .array(tool.detectedPaths.map(ConfigValue.string)),
            "items": .array(itemValues)
        ])
    }

    public func buildMCPListPayload(onlyDrift: Bool) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        let matrix = CrossProviderComparator.buildMCPMatrix(from: scan)
        let driftByName = Dictionary(uniqueKeysWithValues: matrix.rows.map { ($0.serverName, $0) })

        let entries = scan.mcpServers.filter { entry in
            if !onlyDrift { return true }
            return driftByName[entry.name]?.hasDrift ?? false
        }

        return .object([
            "count": .int(Int64(entries.count)),
            "onlyDrift": .bool(onlyDrift),
            "servers": .array(entries.map { entry in
                let row = driftByName[entry.name]
                var obj: [String: ConfigValue] = [
                    "name": .string(entry.name),
                    "toolId": .string(entry.toolId),
                    "toolName": .string(entry.toolName),
                    "sourcePath": .string(entry.sourcePath),
                    "transport": .string(entry.transport),
                    "args": .array(entry.args.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                    "disabled": .bool(entry.disabled),
                    "envKeys": .array(entry.env.keys.sorted().map(ConfigValue.string)),
                    "hasDrift": .bool(row?.hasDrift ?? false),
                    "hasConfigConflict": .bool(row?.hasConfigConflict ?? false)
                ]
                if let cmd = entry.command { obj["command"] = .string(SecretRedactor.redactInlineSecrets(cmd)) }
                if let url = entry.url { obj["url"] = .string(SecretRedactor.redactInlineSecrets(url)) }
                return .object(obj)
            })
        ])
    }

    public func buildSnapshotsPayload() -> ConfigValue {
        let snapshots = snapshotService.listSnapshots(in: backupRoot)
        let formatter = ISO8601DateFormatter()
        return .object([
            "backupRoot": .string(backupRoot.path),
            "count": .int(Int64(snapshots.count)),
            "snapshots": .array(snapshots.map { snap in
                .object([
                    "id": .string(snap.id),
                    "label": .string(snap.manifest.label),
                    "createdAt": .string(formatter.string(from: snap.manifest.createdAt)),
                    "secretMode": .string(snap.manifest.secretMode.rawValue),
                    "rulesetVersion": .string(snap.manifest.rulesetVersion),
                    "entryCount": .int(Int64(snap.manifest.entries.count)),
                    "totalBytes": .int(snap.totalBytes)
                ])
            })
        ])
    }

    public func buildCreateSnapshotPayload(
        label: String,
        secretMode: SecretMode,
        toolIds: [String]?
    ) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        let idSet = toolIds.map(Set.init)
        let record = try snapshotService.createSnapshot(
            label: label,
            secretMode: secretMode,
            toolIds: idSet,
            scanResult: scan,
            backupRoot: backupRoot
        )
        return .object([
            "id": .string(record.id),
            "label": .string(record.manifest.label),
            "secretMode": .string(record.manifest.secretMode.rawValue),
            "entryCount": .int(Int64(record.manifest.entries.count)),
            "totalBytes": .int(record.totalBytes),
            "directoryPath": .string(record.directoryURL.path)
        ])
    }

    public func buildDiffSnapshotPayload(snapshotId: String, onlyChanged: Bool) throws -> ConfigValue {
        let snapshots = snapshotService.listSnapshots(in: backupRoot)
        guard let record = snapshots.first(where: { $0.id == snapshotId || $0.manifest.label == snapshotId }) else {
            throw NSError(domain: "AIEnvMCP", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Snapshot '\(snapshotId)' not found."
            ])
        }
        let verification = snapshotService.verifySnapshot(record)
        let diffs = snapshotService.diffSnapshot(record)
        let filtered = onlyChanged ? diffs.filter { $0.status != .unchanged } : diffs

        return .object([
            "snapshotId": .string(record.id),
            "label": .string(record.manifest.label),
            "secretMode": .string(record.manifest.secretMode.rawValue),
            "integrityValid": .bool(verification.isValid),
            "totalEntries": .int(Int64(diffs.count)),
            "shownEntries": .int(Int64(filtered.count)),
            "entries": .array(filtered.map { item in
                var obj: [String: ConfigValue] = [
                    "toolId": .string(item.entry.toolId),
                    "originalPath": .string(item.entry.originalPath),
                    "status": .string(item.status.rawValue),
                    "entryKind": .string(item.entry.entryKind.rawValue)
                ]
                if let lineDiff = item.diffResult {
                    obj["addedLines"] = .int(Int64(lineDiff.addedCount))
                    obj["removedLines"] = .int(Int64(lineDiff.removedCount))
                    if record.manifest.secretMode == .redacted || item.status == .symlinkChanged {
                        let previewText = record.manifest.secretMode == .redacted
                            ? scrubUnifiedDiffText(lineDiff.unifiedText)
                            : lineDiff.unifiedText
                        obj["diffPreview"] = .string(previewText)
                    }
                }
                return .object(obj)
            })
        ])
    }

    public func buildInstructionAuditPayload() throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let scan = scanner.scan(ruleset: effective)
        let inventory = InstructionAnalyzer.analyze(scan: scan, homeDirectory: scanner.homeDirectory)
        let assessorService = CLIAssessmentService(homeDirectory: scanner.homeDirectory)
        let detectedCLIs = assessorService.detectAvailableCLIs()

        return .object([
            "totalEstimatedTokens": .int(Int64(inventory.totalEstimatedTokens)),
            "documentCount": .int(Int64(inventory.documents.count)),
            "sharedHeadingOverlap": .array(inventory.sharedHeadingOverlap.map(ConfigValue.string)),
            "uniqueHeadingsByTool": .object(inventory.uniqueHeadingsByTool.mapValues { .array($0.map(ConfigValue.string)) }),
            "detectedCLIs": .array(detectedCLIs.map { cli in
                .object([
                    "id": .string(cli.id),
                    "name": .string(cli.name),
                    "provider": .string(cli.provider),
                    "executablePath": .string(cli.executablePath),
                    "version": .string(cli.version)
                ])
            }),
            "documents": .array(inventory.documents.map { doc in
                .object([
                    "toolId": .string(doc.toolId),
                    "toolName": .string(doc.toolName),
                    "itemId": .string(doc.itemId),
                    "path": .string(doc.path),
                    "lineCount": .int(Int64(doc.lineCount)),
                    "byteCount": .int(Int64(doc.byteCount)),
                    "estimatedTokens": .int(Int64(doc.estimatedTokens)),
                    "headings": .array(doc.headings.map(ConfigValue.string)),
                    "content": .string(doc.redactedContent)
                ])
            })
        ])
    }

    public func buildProjectsListPayload() throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let userScan = scanner.scan(ruleset: effective)
        let workspaceRoots = ProjectScopeScanner.defaultWorkspaceRoots(homeDirectory: scanner.homeDirectory)
        let registryData = projectRegistry.load()
        let projectScan = projectScanner.scan(userScan: userScan, workspaceRoots: workspaceRoots, registry: registryData)

        let projectValues: [ConfigValue] = projectScan.projects.map { project in
            .object([
                "name": .string(project.name),
                "path": .string(project.path),
                "displayPath": .string(project.displayPath),
                "directoryExists": .bool(project.directoryExists),
                "registrationSources": .array(project.registrationSources.map { .string($0.rawValue) }),
                "detectedTools": .array(project.detectedToolIds.map(ConfigValue.string)),
                "itemCount": .int(Int64(project.items.count)),
                "mcpCount": .int(Int64(project.mcpServers.count)),
                "overrideCount": .int(Int64(project.overridesUserSettings.count)),
                "diagnosticCount": .int(Int64(project.diagnostics.count)),
                "hasConflictsOrErrors": .bool(project.hasConflictsOrErrors),
                "isHarnessEmpty": .bool(project.isHarnessEmpty),
                "diagnostics": .array(project.diagnostics.map { diag in
                    var dObj: [String: ConfigValue] = [
                        "severity": .string(diag.severity.rawValue),
                        "kind": .string(diag.kind.rawValue),
                        "title": .string(SecretRedactor.redactInlineSecrets(diag.title)),
                        "detail": .string(SecretRedactor.redactInlineSecrets(diag.detail))
                    ]
                    if let p = diag.path {
                        dObj["path"] = .string(SecretRedactor.redactInlineSecrets(p))
                    }
                    return .object(dObj)
                })
            ])
        }

        return .object([
            "workspaceRoots": .array(projectScan.workspaceRoots.map(ConfigValue.string)),
            "count": .int(Int64(projectScan.projects.count)),
            "activeCount": .int(Int64(projectScan.activeProjects.count)),
            "staleCount": .int(Int64(projectScan.staleProjects.count)),
            "projects": .array(projectValues)
        ])
    }

    public func buildProjectHarnessPayload(projectPath rawProjectPath: String) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let userScan = scanner.scan(ruleset: effective)
        let project = try resolveProject(at: rawProjectPath, userScan: userScan)
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        let agentsHubURL = scanner.homeDirectory.appendingPathComponent(".agents", isDirectory: true).standardizedFileURL

        func encodeItem(_ item: ProjectConfigItem) -> ConfigValue {
            var obj: [String: ConfigValue] = [
                "relativePath": .string(item.relativePath),
                "toolId": .string(item.toolId),
                "toolName": .string(item.toolName),
                "kind": .string(item.kind.rawValue),
                "format": .string(item.format.rawValue),
                "status": .string(SecretRedactor.redactInlineSecrets(item.componentStatus.displayLabel)),
                "hasError": .bool(item.componentStatus.isError),
                "isSymlink": .bool(item.symlinkInfo.isSymlink),
                "childCount": .int(Int64(item.childCount))
            ]
            if let symTarget = item.symlinkInfo.target {
                obj["symlinkTarget"] = .string(SecretRedactor.redactInlineSecrets(symTarget))
            }
            if let parseError = item.parseError {
                obj["parseError"] = .string(SecretRedactor.redactInlineSecrets(parseError))
            }
            if let parsed = item.parsedValue {
                let (redacted, redactedPaths) = SecretRedactor.redact(parsed)
                obj["redactedConfig"] = redacted
                if !redactedPaths.isEmpty {
                    obj["redactedKeyCount"] = .int(Int64(redactedPaths.count))
                }
            } else if item.kind == .rules && item.format != .directory && !item.componentStatus.isError {
                let resolvedTarget = item.symlinkInfo.isSymlink ? item.resolvedURL.resolvingSymlinksInPath() : item.resolvedURL
                if PathUtilities.isWithinDirectory(resolvedTarget, root: projectURL)
                    || PathUtilities.isWithinDirectory(resolvedTarget, root: agentsHubURL),
                   let rawText = try? PathUtilities.safeReadString(at: item.resolvedURL) {
                    let estTokens = InstructionAnalyzer.estimateTokenCount(for: rawText)
                    obj["estimatedTokens"] = .int(Int64(estTokens))
                    let scrubbed = SecretRedactor.redactInlineSecrets(rawText)
                    let maxChars = 4_000
                    let snippet = scrubbed.count > maxChars
                        ? String(scrubbed.prefix(maxChars)) + "\n... [truncated]"
                        : scrubbed
                    obj["redactedSnippet"] = .string(snippet)
                }
            }
            return .object(obj)
        }

        let mcpValues: [ConfigValue] = project.mcpServers.map { entry in
            var obj: [String: ConfigValue] = [
                "name": .string(entry.name),
                "toolId": .string(entry.toolId),
                "toolName": .string(entry.toolName),
                "sourcePath": .string(entry.sourcePath),
                "transport": .string(entry.transport),
                "args": .array(entry.args.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                "disabled": .bool(entry.disabled),
                "envKeys": .array(entry.env.keys.sorted().map(ConfigValue.string))
            ]
            if let cmd = entry.command {
                obj["command"] = .string(SecretRedactor.redactInlineSecrets(cmd))
            }
            if let url = entry.url {
                obj["url"] = .string(SecretRedactor.redactInlineSecrets(url))
            }
            return .object(obj)
        }

        let overrideValues: [ConfigValue] = project.overridesUserSettings.map { entry in
            var obj: [String: ConfigValue] = [
                "category": .string(entry.category),
                "toolId": .string(entry.toolId),
                "toolName": .string(entry.toolName),
                "keyName": .string(entry.keyName),
                "projectValue": .string(SecretRedactor.redactInlineSecrets(entry.projectValue)),
                "isConflict": .bool(entry.isConflict)
            ]
            if let userVal = entry.userValue {
                obj["userValue"] = .string(SecretRedactor.redactInlineSecrets(userVal))
            }
            return .object(obj)
        }

        let diagnosticValues: [ConfigValue] = project.diagnostics.map { diag in
            var obj: [String: ConfigValue] = [
                "severity": .string(diag.severity.rawValue),
                "kind": .string(diag.kind.rawValue),
                "toolId": .string(diag.toolId),
                "toolName": .string(diag.toolName),
                "title": .string(SecretRedactor.redactInlineSecrets(diag.title)),
                "detail": .string(SecretRedactor.redactInlineSecrets(diag.detail))
            ]
            if let path = diag.path {
                obj["path"] = .string(SecretRedactor.redactInlineSecrets(path))
            }
            return .object(obj)
        }

        return .object([
            "name": .string(project.name),
            "path": .string(project.path),
            "displayPath": .string(project.displayPath),
            "directoryExists": .bool(project.directoryExists),
            "registrationSources": .array(project.registrationSources.map { .string($0.rawValue) }),
            "detectedTools": .array(project.detectedToolIds.map(ConfigValue.string)),
            "isHarnessEmpty": .bool(project.isHarnessEmpty),
            "hasConflictsOrErrors": .bool(project.hasConflictsOrErrors),
            "inheritedBaseline": .object([
                "tools": .array(project.inheritedBaseline.inheritedGlobalTools.map(ConfigValue.string)),
                "mcpNames": .array(project.inheritedBaseline.inheritedGlobalMCPNames.map(ConfigValue.string)),
                "skillNames": .array(project.inheritedBaseline.inheritedGlobalSkillNames.map(ConfigValue.string))
            ]),
            "instructions": .array(project.instructionItems.map(encodeItem)),
            "mcpServers": .array(mcpValues),
            "skillsAndPrompts": .array(project.skillAndPromptItems.map(encodeItem)),
            "hooksAndSettings": .array(project.hookAndSettingsItems.map(encodeItem)),
            "overridesUserSettings": .array(overrideValues),
            "diagnostics": .array(diagnosticValues)
        ])
    }

    public func buildAssessProjectPayload(projectPath rawProjectPath: String) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let userScan = scanner.scan(ruleset: effective)
        let project = try resolveProject(at: rawProjectPath, userScan: userScan)
        let goalProfile = projectRegistry.goalProfile(for: project.path)
            ?? goalInferenceService.inferGoalProfile(for: project)
        let assessment = harnessAssessor.assess(project: project, userScan: userScan, goalProfile: goalProfile)

        let formatter = ISO8601DateFormatter()
        return .object([
            "projectName": .string(assessment.projectName),
            "projectPath": .string(assessment.projectPath),
            "assessedAt": .string(formatter.string(from: assessment.assessedAt)),
            "healthStatus": .string(assessment.healthStatus.rawValue),
            "overallScore": .int(Int64(assessment.overallScore)),
            "summary": .string(SecretRedactor.redactInlineSecrets(assessment.summary)),
            "criticalCount": .int(Int64(assessment.criticalCount)),
            "warningCount": .int(Int64(assessment.warningCount)),
            "infoCount": .int(Int64(assessment.infoCount)),
            "categoryScores": .array(assessment.categoryScores.map { cat in
                .object([
                    "category": .string(cat.category.rawValue),
                    "displayName": .string(cat.category.displayName),
                    "score": .int(Int64(cat.score)),
                    "weight": .double(cat.weight),
                    "findingCount": .int(Int64(cat.findingCount)),
                    "summary": .string(cat.summary)
                ])
            }),
            "findings": .array(assessment.findings.map { finding in
                var obj: [String: ConfigValue] = [
                    "id": .string(finding.id),
                    "severity": .string(finding.severity.rawValue),
                    "category": .string(finding.category.rawValue),
                    "title": .string(SecretRedactor.redactInlineSecrets(finding.title)),
                    "message": .string(SecretRedactor.redactInlineSecrets(finding.message)),
                    "remediation": .string(SecretRedactor.redactInlineSecrets(finding.remediation))
                ]
                if let rel = finding.targetRelativePath {
                    obj["targetRelativePath"] = .string(rel)
                }
                return .object(obj)
            })
        ])
    }

    public func buildImproveProjectPayload(
        projectPath rawProjectPath: String,
        apply: Bool = false,
        goalSummary: String? = nil
    ) throws -> ConfigValue {
        let effective = try rulesetManager.loadEffectiveRuleset()
        let userScan = scanner.scan(ruleset: effective)
        let project = try resolveProject(at: rawProjectPath, userScan: userScan)

        var goalProfile = projectRegistry.goalProfile(for: project.path)
            ?? goalInferenceService.inferGoalProfile(for: project)
        if let goalSummary {
            let trimmed = goalSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                goalProfile.summary = SecretRedactor.redactInlineSecrets(trimmed)
            }
        }

        let assessment = harnessAssessor.assess(project: project, userScan: userScan, goalProfile: goalProfile)
        let plan = harnessImprover.generatePlan(
            project: project,
            assessment: assessment,
            goalProfile: goalProfile,
            userScan: userScan
        )

        let selectedIds = Set(plan.actions.map(\.id))
        let validationErrors = plan.actions.isEmpty ? [] : harnessImprover.validatePlan(plan, selectedActionIds: selectedIds)

        var applyResult: HarnessApplyResult?
        if apply && !plan.actions.isEmpty {
            applyResult = try harnessImprover.applyPlan(plan, selectedActionIds: selectedIds)
        }

        var obj: [String: ConfigValue] = [
            "projectName": .string(plan.projectName),
            "projectPath": .string(plan.projectPath),
            "applied": .bool(applyResult != nil),
            "actionCount": .int(Int64(plan.actions.count)),
            "validationErrors": .array(validationErrors.map(ConfigValue.string)),
            "notes": .array(plan.notes.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
            "goalProfile": .object([
                "preset": .string(goalProfile.preset.rawValue),
                "summary": .string(SecretRedactor.redactInlineSecrets(goalProfile.summary)),
                "primaryStacks": .array(goalProfile.primaryStacks.map(ConfigValue.string)),
                "verificationCommands": .array(goalProfile.verificationCommands.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                "constraints": .array(goalProfile.constraints.map { .string(SecretRedactor.redactInlineSecrets($0)) }),
                "targetTools": .array(goalProfile.targetTools.map(ConfigValue.string))
            ]),
            "actions": .array(plan.actions.map { action in
                var aObj: [String: ConfigValue] = [
                    "id": .string(action.id),
                    "title": .string(SecretRedactor.redactInlineSecrets(action.title)),
                    "rationale": .string(SecretRedactor.redactInlineSecrets(action.rationale)),
                    "category": .string(action.category.rawValue),
                    "targetRelativePath": .string(action.targetRelativePath),
                    "operation": .string(action.operation.rawValue),
                    "isValidSyntax": .bool(action.validationResult.isValid),
                    "addedLines": .int(Int64(action.diff.addedCount)),
                    "removedLines": .int(Int64(action.diff.removedCount)),
                    "previewOriginal": .string(SecretRedactor.redactInlineSecrets(action.previewOriginal)),
                    "previewModified": .string(SecretRedactor.redactInlineSecrets(action.previewModified)),
                    "diffPreview": .string(SecretRedactor.redactInlineSecrets(action.diff.unifiedText))
                ]
                if let valMsg = action.validationResult.message {
                    aObj["validationMessage"] = .string(SecretRedactor.redactInlineSecrets(valMsg))
                }
                return .object(aObj)
            })
        ]

        if let applyResult {
            obj["rollbackBatchId"] = .string(applyResult.batch.id)
            obj["rollbackDirectoryPath"] = .string(applyResult.batch.batchDirectoryPath)
            obj["appliedPaths"] = .array(applyResult.appliedRelativePaths.map(ConfigValue.string))
            obj["applySummary"] = .string(applyResult.summary)
        }

        return .object(obj)
    }

    private func resolveProject(at rawProjectPath: String, userScan: ScanResult) throws -> DiscoveredProject {
        let targetURL = PathUtilities.expandTilde(rawProjectPath, homeDirectory: scanner.homeDirectory).standardizedFileURL
        let workspaceRoots = ProjectScopeScanner.defaultWorkspaceRoots(homeDirectory: scanner.homeDirectory)
        let registryData = projectRegistry.load()
        let projectScan = projectScanner.scan(userScan: userScan, workspaceRoots: workspaceRoots, registry: registryData)

        if let matched = projectScan.projects.first(where: {
            PathUtilities.expandTilde($0.path, homeDirectory: scanner.homeDirectory).standardizedFileURL.path == targetURL.path
        }) {
            return matched
        }

        if PathUtilities.isDirectory(at: targetURL) {
            return projectScanner.scanSingleProject(at: targetURL, userScan: userScan)
        }

        throw NSError(domain: "AIEnvMCP", code: 404, userInfo: [
            NSLocalizedDescriptionKey: "Project directory '\(rawProjectPath)' not found."
        ])
    }

    // MARK: - Tool & Resource Schemas

    private func toolDefinitions() -> ConfigValue {
        .array([
            toolDef(
                name: "aienv_overview",
                description: "Get a high-level summary of detected local AI tools, ruleset version, MCP count, skill/rule count, health diagnostics, and latest backup snapshot.",
                properties: [:],
                required: []
            ),
            toolDef(
                name: "aienv_compare_providers",
                description: "Compare settings/models, MCP servers, and skills/rules across installed AI providers to detect configuration drift.",
                properties: [
                    "scope": .object([
                        "type": .string("string"),
                        "enum": .array([.string("all"), .string("settings"), .string("mcp"), .string("assets")]),
                        "description": .string("Comparison scope (default: all)")
                    ]),
                    "onlyDifferences": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, return only items with differences or drift.")
                    ])
                ],
                required: []
            ),
            toolDef(
                name: "aienv_get_tool_config",
                description: "Inspect a specific AI tool's configuration items with automatic secret redaction and auth-file protection.",
                properties: [
                    "toolId": .object([
                        "type": .string("string"),
                        "description": .string("Tool identifier (e.g. claude-code, codex, antigravity, cursor, chatgpt-desktop, devin, lm-studio)")
                    ]),
                    "itemId": .object([
                        "type": .string("string"),
                        "description": .string("Optional specific item id to inspect")
                    ]),
                    "includeVolatile": .object([
                        "type": .string("boolean"),
                        "description": .string("Include noisy cache/window-state keys (default: false)")
                    ])
                ],
                required: ["toolId"]
            ),
            toolDef(
                name: "aienv_list_mcp_servers",
                description: "List all MCP servers configured across local AI tools with drift status and env key names (secret values remain masked).",
                properties: [
                    "onlyDrift": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, show only servers with config conflict or partial coverage.")
                    ])
                ],
                required: []
            ),
            toolDef(
                name: "aienv_list_snapshots",
                description: "List existing AIEnv backup snapshots.",
                properties: [:],
                required: []
            ),
            toolDef(
                name: "aienv_create_snapshot",
                description: "Create a backup snapshot of local AI configurations before making changes.",
                properties: [
                    "label": .object([
                        "type": .string("string"),
                        "description": .string("Human-readable label for the snapshot")
                    ]),
                    "secretMode": .object([
                        "type": .string("string"),
                        "enum": .array([.string("redacted"), .string("full")]),
                        "description": .string("Secret handling mode (default: redacted)")
                    ]),
                    "toolIds": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Optional list of tool IDs to include")
                    ])
                ],
                required: ["label"]
            ),
            toolDef(
                name: "aienv_diff_snapshot",
                description: "Compare a backup snapshot against current local configuration files.",
                properties: [
                    "snapshotId": .object([
                        "type": .string("string"),
                        "description": .string("Snapshot ID or label")
                    ]),
                    "onlyChanged": .object([
                        "type": .string("boolean"),
                        "description": .string("When true (default), return only modified or missing entries.")
                    ])
                ],
                required: ["snapshotId"]
            ),
            toolDef(
                name: "aienv_instruction_audit",
                description: "Audit global instruction files (CLAUDE.md, AGENTS.md, GEMINI.md, rules/*) for token cost, heading overlap across providers, redacted content, and detected local AI CLIs.",
                properties: [:],
                required: []
            ),
            toolDef(
                name: "aienv_list_projects",
                description: "List discovered and manually registered projects with registration sources, detected AI tools, harness item/MCP counts, and error status.",
                properties: [:],
                required: []
            ),
            toolDef(
                name: "aienv_get_project_harness",
                description: "Inspect a project's applied AI harness structure (tools, instructions, MCP servers with env key names only, skills/prompts, hooks/settings, overrides, and diagnostics) with secret redaction.",
                properties: [
                    "projectPath": .object([
                        "type": .string("string"),
                        "description": .string("Path to the project directory (supports ~ expansion)")
                    ])
                ],
                required: ["projectPath"]
            ),
            toolDef(
                name: "aienv_assess_project",
                description: "Assess a project's applied AI harness across integrity, security, MCP/hooks, instructions, tool coverage, and goal alignment with redacted findings.",
                properties: [
                    "projectPath": .object([
                        "type": .string("string"),
                        "description": .string("Path to the project directory (supports ~ expansion)")
                    ])
                ],
                required: ["projectPath"]
            ),
            toolDef(
                name: "aienv_improve_project",
                description: "Generate a goal-aligned harness improvement plan with redacted line diffs, or atomically apply improvements with rollback backup when apply is true.",
                properties: [
                    "projectPath": .object([
                        "type": .string("string"),
                        "description": .string("Path to the project directory (supports ~ expansion)")
                    ]),
                    "apply": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, validate and apply improvements atomically with a rollback batch (default: false preview only)")
                    ]),
                    "goalSummary": .object([
                        "type": .string("string"),
                        "description": .string("Optional project goal summary override")
                    ])
                ],
                required: ["projectPath"]
            )
        ])
    }

    private func toolDef(
        name: String,
        description: String,
        properties: [String: ConfigValue],
        required: [String]
    ) -> ConfigValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object(properties),
                "required": .array(required.map(ConfigValue.string)),
                "additionalProperties": .bool(false)
            ])
        ])
    }

    private func resourceDefinitions() -> ConfigValue {
        .array([
            resourceDef(uri: "aienv://overview", name: "AIEnv Overview", description: "Summary of detected AI tools, diagnostics, and backups"),
            resourceDef(uri: "aienv://compare/settings", name: "Provider Settings Comparison", description: "Cross-provider settings and model matrix"),
            resourceDef(uri: "aienv://compare/mcp", name: "MCP Drift Matrix", description: "Cross-provider MCP server comparison"),
            resourceDef(uri: "aienv://compare/assets", name: "Skills & Rules Matrix", description: "Cross-provider skills, rules, agents, and hooks matrix"),
            resourceDef(uri: "aienv://instructions", name: "Global Instruction Audit", description: "Token counts, heading overlap, and redacted contents of CLAUDE.md, AGENTS.md, GEMINI.md"),
            resourceDef(uri: "aienv://projects", name: "Discovered & Registered Projects", description: "List of discovered and manually registered projects with harness summaries"),
            resourceDef(uri: "aienv://ruleset", name: "Active AIEnv Ruleset", description: "Currently active tool definitions")
        ])
    }

    private func resourceDef(uri: String, name: String, description: String) -> ConfigValue {
        .object([
            "uri": .string(uri),
            "name": .string(name),
            "description": .string(description),
            "mimeType": .string("application/json")
        ])
    }

    // MARK: - Helpers

    private func scrubUnifiedDiffText(_ unified: String) -> String {
        guard !unified.isEmpty else { return unified }
        return unified
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { line in
                if line.hasPrefix("+ ") || line.hasPrefix("- ") || line.hasPrefix("  ") {
                    let prefix = String(line.prefix(2))
                    let body = String(line.dropFirst(2))
                    return prefix + SecretRedactor.redactInlineSecrets(body)
                }
                return SecretRedactor.redactInlineSecrets(line)
            }
            .joined(separator: "\n")
    }

    private func filterVolatileKeys(in value: ConfigValue, volatilePatterns: [String]) -> ConfigValue {
        guard !volatilePatterns.isEmpty, case let .object(dict) = value else {
            return value
        }
        var filtered: [String: ConfigValue] = [:]
        var omittedKeys: [String] = []
        for (k, v) in dict {
            if PathUtilities.matchesAnyPattern(k, patterns: volatilePatterns) {
                omittedKeys.append(k)
            } else {
                filtered[k] = v
            }
        }
        if !omittedKeys.isEmpty {
            filtered["_omittedVolatileKeys"] = .array(omittedKeys.sorted().map(ConfigValue.string))
        }
        return .object(filtered)
    }

    private func successResponse(id: ConfigValue, result: ConfigValue) -> ConfigValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }

    private func errorResponse(id: ConfigValue, code: Int, message: String) -> ConfigValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(Int64(code)),
                "message": .string(message)
            ])
        ])
    }

    private func toolCallError(id: ConfigValue, message: String) -> ConfigValue {
        successResponse(id: id, result: .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(message)
                ])
            ]),
            "isError": .bool(true)
        ]))
    }

    private func encodeJSONLine(_ value: ConfigValue) -> String {
        guard let data = try? JSONCodec.encode(value, prettyPrinted: false),
              let str = String(data: data, encoding: .utf8) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal serialization error"}}"#
        }
        return str
    }
}
