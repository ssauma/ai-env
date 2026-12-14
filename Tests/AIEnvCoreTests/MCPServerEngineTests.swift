import XCTest
@testable import AIEnvCore

final class MCPServerEngineTests: XCTestCase {
    private func makeSandbox() throws -> (home: URL, rulesetDir: URL, backupRoot: URL, server: AIEnvMCPServer) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-mcp-test-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        let backupRoot = root.appendingPathComponent("backups", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        // Claude Code
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try """
        {
          "model": "claude-opus-5",
          "env": {
            "OPENAI_API_KEY": "sk-super-secret-value-99999",
            "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"
          }
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        try """
        {
          "cachedFeatureFlags": { "flag1": true },
          "mcpServers": {
            "github-mcp-server": {
              "command": "npx",
              "args": ["-y", "gh-mcp"],
              "env": {
                "GITHUB_PERSONAL_ACCESS_TOKEN": "ghp_secret_token_value"
              }
            }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        // Codex with auth.json and differing MCP
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try """
        model = "gpt-5.4"
        model_reasoning_effort = "high"

        [mcp_servers.github-mcp-server]
        command = "npx"
        args = ["-y", "other-gh-mcp"]
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try "{\"access_token\":\"top-secret-codex-token\"}".write(
            to: home.appendingPathComponent(".codex/auth.json"),
            atomically: true,
            encoding: .utf8
        )

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let scanner = ScannerService(homeDirectory: home)
        let snapService = SnapshotService(homeDirectory: home)
        let server = AIEnvMCPServer(
            rulesetManager: rm,
            scanner: scanner,
            snapshotService: snapService,
            backupRoot: backupRoot
        )
        return (home, rulesetDir, backupRoot, server)
    }

    func testMCPHandshakeToolsResourcesAndRedaction() throws {
        let (home, _, _, server) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        // 1. Initialize
        let initRespLine = try XCTUnwrap(server.handleRequestLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
        let initResp = try JSONCodec.parse(initRespLine)
        XCTAssertEqual(initResp.value(atKeyPath: "result.protocolVersion")?.stringValue, "2025-03-26")
        XCTAssertEqual(initResp.value(atKeyPath: "result.serverInfo.name")?.stringValue, "ai-env")

        // 2. Notification must NOT emit response
        XCTAssertNil(server.handleRequestLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))

        // 3. Ping & tools/list
        let pingResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)))
        XCTAssertNotNil(pingResp.value(atKeyPath: "result"))

        let listResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)))
        let tools = listResp.value(atKeyPath: "result.tools")?.arrayValue ?? []
        XCTAssertEqual(tools.count, 12)
        let toolNames = Set(tools.compactMap { $0.value(atKeyPath: "name")?.stringValue })
        XCTAssertTrue(toolNames.contains("aienv_list_projects"))
        XCTAssertTrue(toolNames.contains("aienv_get_project_harness"))
        XCTAssertTrue(toolNames.contains("aienv_assess_project"))
        XCTAssertTrue(toolNames.contains("aienv_improve_project"))

        // 4. aienv_get_tool_config redacts secrets & omits volatile keys by default
        let getToolReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"aienv_get_tool_config","arguments":{"toolId":"claude-code"}}}"#
        let getToolResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(getToolReq)))
        let textPayload = try XCTUnwrap(getToolResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertFalse(textPayload.contains("sk-super-secret-value-99999"))
        XCTAssertFalse(textPayload.contains("ghp_secret_token_value"))
        XCTAssertTrue(textPayload.contains(SecretRedactor.redactedPlaceholder))
        XCTAssertTrue(textPayload.contains("cachedFeatureFlags")) // listed under _omittedVolatileKeys

        // 5. Auth files must be blocked for codex
        let codexReq = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"aienv_get_tool_config","arguments":{"toolId":"codex"}}}"#
        let codexResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(codexReq)))
        let codexText = try XCTUnwrap(codexResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertFalse(codexText.contains("top-secret-codex-token"))
        XCTAssertTrue(codexText.contains("Auth credential items are blocked"))

        // 6. aienv_list_mcp_servers shows envKeys only, never env values
        let mcpReq = #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"aienv_list_mcp_servers","arguments":{"onlyDrift":true}}}"#
        let mcpResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(mcpReq)))
        let mcpText = try XCTUnwrap(mcpResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(mcpText.contains("GITHUB_PERSONAL_ACCESS_TOKEN"))
        XCTAssertFalse(mcpText.contains("ghp_secret_token_value"))

        // 7. Create snapshot & diff snapshot via MCP
        let createSnapReq = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"aienv_create_snapshot","arguments":{"label":"mcp-snap","secretMode":"redacted"}}}"#
        let createSnapResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(createSnapReq)))
        let createText = try XCTUnwrap(createSnapResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        let createdObj = try JSONCodec.parse(createText)
        let snapId = try XCTUnwrap(createdObj.value(atKeyPath: "id")?.stringValue)

        // Mutate a file and diff
        try "{\"model\":\"claude-sonnet-5\"}\n".write(
            to: home.appendingPathComponent(".claude/settings.json"),
            atomically: true,
            encoding: .utf8
        )
        let diffReq = #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"aienv_diff_snapshot","arguments":{"snapshotId":""# + snapId + #""}}}"#
        let diffResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(diffReq)))
        let diffText = try XCTUnwrap(diffResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(diffText.contains("modified"))

        // 8. Resources list & read
        let resList = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(#"{"jsonrpc":"2.0","id":9,"method":"resources/list"}"#)))
        let resources = resList.value(atKeyPath: "result.resources")?.arrayValue ?? []
        XCTAssertEqual(resources.count, 7)
        let resourceURIs = Set(resources.compactMap { $0.value(atKeyPath: "uri")?.stringValue })
        XCTAssertTrue(resourceURIs.contains("aienv://projects"))
        let resRead = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(#"{"jsonrpc":"2.0","id":10,"method":"resources/read","params":{"uri":"aienv://compare/mcp"}}"#)))
        let resText = try XCTUnwrap(resRead.value(atKeyPath: "result.contents")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(resText.contains("github-mcp-server"))
    }

    func testCLIModeAndSkillInstallation() throws {
        let (home, _, _, server) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        // CLI mode
        let (exit1, out1) = server.executeCLI(arguments: ["overview"])
        XCTAssertEqual(exit1, 0)
        let parsedOverview = try JSONCodec.parse(out1)
        XCTAssertGreaterThanOrEqual(parsedOverview.value(atKeyPath: "detectedToolCount")?.intValue ?? 0, 2)
        let installedIds = Set((parsedOverview.value(atKeyPath: "installedTools")?.arrayValue ?? []).compactMap { $0.value(atKeyPath: "id")?.stringValue })
        XCTAssertTrue(installedIds.contains("claude-code"))
        XCTAssertTrue(installedIds.contains("codex"))

        let (exit2, out2) = server.executeCLI(arguments: ["compare", "--scope", "settings", "--only-diff"])
        XCTAssertEqual(exit2, 0)
        XCTAssertTrue(out2.contains("claude-opus-5"))

        // Skill installation into sandbox home
        let result = try LLMIntegrationService.installSkill(
            homeDirectory: home,
            linkToClaude: true,
            linkToCodex: true,
            linkToCursor: true
        )
        XCTAssertEqual(result.skillFilePath, "~/.agents/skills/ai-env/SKILL.md")
        XCTAssertEqual(result.linkedPaths.count, 2) // .claude and .codex exist; .cursor skipped
        let status = LLMIntegrationService.skillInstallationStatus(homeDirectory: home)
        XCTAssertTrue(status.isSharedSkillInstalled)
        XCTAssertTrue(status.isLinkedInClaude)
        XCTAssertTrue(status.isLinkedInCodex)
        XCTAssertFalse(status.isLinkedInCursor)

        // Uninstall skill cleanly removes shared dir & symlinks
        try LLMIntegrationService.uninstallSkill(homeDirectory: home)
        let afterUninstall = LLMIntegrationService.skillInstallationStatus(homeDirectory: home)
        XCTAssertFalse(afterUninstall.isSharedSkillInstalled)
        XCTAssertFalse(afterUninstall.isLinkedInClaude)
        XCTAssertFalse(afterUninstall.isLinkedInCodex)

        // Snippet helpers
        let jsonSnippet = LLMIntegrationService.generateJSONSnippet(binaryPath: "/Applications/AIEnv.app/Contents/MacOS/ai-env-mcp")
        XCTAssertTrue(jsonSnippet.contains("ai-env"))
        let tomlSnippet = LLMIntegrationService.generateTOMLSnippet(binaryPath: "/Applications/AIEnv.app/Contents/MacOS/ai-env-mcp")
        XCTAssertTrue(tomlSnippet.contains("[mcp_servers.ai-env]"))
    }

    func testProjectMCPToolsResourcesCLISubcommandsSandboxingAndRedaction() throws {
        let (home, _, _, server) = try makeSandbox()
        let root = home.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        // Registered workspace project with a secret in .mcp.json and markdown instructions
        let projectsDir = home.appendingPathComponent("Projects", isDirectory: true)
        let appDir = projectsDir.appendingPathComponent("demo-swift", isDirectory: true)
        try fm.createDirectory(at: appDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\n".write(to: appDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let rawMCPSecret = "ghp_mcpProjectSecretToken123456"
        let rawMDSecret = "sk-proj-markdownProjectSecret123456"
        try """
        {
          "mcpServers": {
            "demo-gh": {
              "command": "/usr/bin/true",
              "env": { "GITHUB_TOKEN": "\(rawMCPSecret)" }
            }
          }
        }
        """.write(to: appDir.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        try "# Demo\nNever leak \(rawMDSecret)\n".write(to: appDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)

        // Unregistered project outside ~/Projects
        let unregisteredDir = root.appendingPathComponent("unregistered-rust", isDirectory: true)
        try fm.createDirectory(at: unregisteredDir, withIntermediateDirectories: true)
        try "[package]\nname = \"unreg\"\nversion = \"0.1.0\"\n".write(
            to: unregisteredDir.appendingPathComponent("Cargo.toml"),
            atomically: true,
            encoding: .utf8
        )

        // Verify --home sandboxing places project registry & backups inside sandbox home
        XCTAssertEqual(server.projectRegistry.storageURL.path, home.appendingPathComponent(".ai-env/projects.json").path)
        XCTAssertEqual(server.harnessImprover.rollbackRootDirectory.path, home.appendingPathComponent(".ai-env/project-backups").path)

        // 1. aienv_list_projects & aienv://projects resource
        let listProjResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(
            #"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"aienv_list_projects","arguments":{}}}"#
        )))
        let listProjText = try XCTUnwrap(listProjResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        let listProjJSON = try JSONCodec.parse(listProjText)
        XCTAssertEqual(listProjJSON.value(atKeyPath: "count")?.intValue, 1)
        XCTAssertEqual(listProjJSON.value(atKeyPath: "projects")?.arrayValue?.first?.value(atKeyPath: "name")?.stringValue, "demo-swift")

        let projResResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(
            #"{"jsonrpc":"2.0","id":21,"method":"resources/read","params":{"uri":"aienv://projects"}}"#
        )))
        let projResText = try XCTUnwrap(projResResp.value(atKeyPath: "result.contents")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(projResText.contains("demo-swift"))
        XCTAssertFalse(projResText.contains(rawMCPSecret))
        XCTAssertFalse(projResText.contains(rawMDSecret))

        // 2. aienv_get_project_harness with `~` expansion + strict secret redaction
        let harnessReq = #"{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"aienv_get_project_harness","arguments":{"projectPath":"~/Projects/demo-swift"}}}"#
        let harnessResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(harnessReq)))
        let harnessText = try XCTUnwrap(harnessResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertFalse(harnessText.contains(rawMCPSecret))
        XCTAssertFalse(harnessText.contains(rawMDSecret))
        XCTAssertTrue(harnessText.contains(SecretRedactor.redactedPlaceholder))
        XCTAssertTrue(harnessText.contains("GITHUB_TOKEN"))
        let harnessJSON = try JSONCodec.parse(harnessText)
        XCTAssertEqual(harnessJSON.value(atKeyPath: "name")?.stringValue, "demo-swift")

        // Unregistered path lookup succeeds via scanSingleProject fallback
        let unregHarnessReq = #"{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"aienv_get_project_harness","arguments":{"projectPath":""# + unregisteredDir.path + #""}}}"#
        let unregHarnessResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(unregHarnessReq)))
        let unregText = try XCTUnwrap(unregHarnessResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(unregText.contains("unregistered-rust"))

        // 3. aienv_assess_project masks secrets and returns structured category scores
        let assessReq = #"{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"aienv_assess_project","arguments":{"projectPath":"~/Projects/demo-swift"}}}"#
        let assessResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(assessReq)))
        let assessText = try XCTUnwrap(assessResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertFalse(assessText.contains(rawMCPSecret))
        XCTAssertFalse(assessText.contains(rawMDSecret))
        let assessJSON = try JSONCodec.parse(assessText)
        XCTAssertEqual(assessJSON.value(atKeyPath: "healthStatus")?.stringValue, "critical")
        XCTAssertEqual(assessJSON.value(atKeyPath: "categoryScores")?.arrayValue?.count, 6)

        // 4. aienv_improve_project preview (apply: false) leaves disk untouched and scrubs previews
        let previewReq = #"{"jsonrpc":"2.0","id":25,"method":"tools/call","params":{"name":"aienv_improve_project","arguments":{"projectPath":"~/Projects/demo-swift","apply":false}}}"#
        let previewResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(previewReq)))
        let previewText = try XCTUnwrap(previewResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertFalse(previewText.contains(rawMCPSecret))
        XCTAssertFalse(previewText.contains(rawMDSecret))
        let previewJSON = try JSONCodec.parse(previewText)
        XCTAssertEqual(previewJSON.value(atKeyPath: "applied")?.boolValue, false)
        XCTAssertGreaterThan(previewJSON.value(atKeyPath: "actionCount")?.intValue ?? 0, 0)
        XCTAssertFalse(fm.fileExists(atPath: appDir.appendingPathComponent("AGENTS.md").path))

        // 5. CLI subcommands (`projects`, `project`, `assess-project`, `improve-project --apply`)
        let (pExit, pOut) = server.executeCLI(arguments: ["projects"])
        XCTAssertEqual(pExit, 0)
        XCTAssertTrue(pOut.contains("demo-swift"))

        let (prExit, prOut) = server.executeCLI(arguments: ["project", unregisteredDir.path])
        XCTAssertEqual(prExit, 0)
        XCTAssertTrue(prOut.contains("unregistered-rust"))

        let (apExit, apOut) = server.executeCLI(arguments: ["assess-project", "~/Projects/demo-swift"])
        XCTAssertEqual(apExit, 0)
        XCTAssertFalse(apOut.contains(rawMCPSecret))
        XCTAssertFalse(apOut.contains(rawMDSecret))

        let (ipExit, ipOut) = server.executeCLI(arguments: ["improve-project", unregisteredDir.path, "--apply"])
        XCTAssertEqual(ipExit, 0)
        let ipJSON = try JSONCodec.parse(ipOut)
        XCTAssertEqual(ipJSON.value(atKeyPath: "applied")?.boolValue, true)
        XCTAssertNotNil(ipJSON.value(atKeyPath: "rollbackBatchId")?.stringValue)
        XCTAssertTrue(fm.fileExists(atPath: unregisteredDir.appendingPathComponent("AGENTS.md").path))
        // Rollback directory created inside sandbox home
        let batches = server.harnessImprover.listRollbackBatches(for: unregisteredDir.path)
        XCTAssertEqual(batches.count, 1)
    }

    func testMCPToolConfigParseErrorRedactsUnquotedTOMLSecret() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-mcp-parse-err-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)

        let rawSecret = "sk-unquoted-toml-secret-987654321"
        try "api_key = \(rawSecret)\n".write(
            to: home.appendingPathComponent(".codex/config.toml"),
            atomically: true,
            encoding: .utf8
        )

        let rm = RulesetManager(storageDirectory: root.appendingPathComponent("rulesets", isDirectory: true))
        let scanner = ScannerService(homeDirectory: home)
        let server = AIEnvMCPServer(
            rulesetManager: rm,
            scanner: scanner,
            snapshotService: SnapshotService(homeDirectory: home),
            backupRoot: root.appendingPathComponent("backups")
        )
        let payload = try server.buildToolConfigPayload(toolId: "codex", itemId: "config-toml", includeVolatile: false)
        let encoded = try JSONCodec.encodeString(payload, prettyPrinted: true)
        XCTAssertFalse(encoded.contains(rawSecret), "buildToolConfigPayload leaked raw secret in parseError: \(encoded)")
    }

    func testRedactedSnapshotDiffViaMCPAndCLIDoesNotLeakLocalSecrets() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-snapshot-diff-reg-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        let backupRoot = root.appendingPathComponent("backups", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)

        let rawJSONSecret = "sk-proj-snapshotDiffSecret9876543210"
        let rawPlainSecret = "plain-nonprefixed-secret-value-xyz"

        try """
        {
          "mcpServers": {
            "global-fs": {
              "command": "/bin/echo",
              "args": ["ok"],
              "env": {
                "API_KEY": "\(rawJSONSecret)"
              }
            }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        try """
        model = "gpt-5"
        api_key = "\(rawPlainSecret)"
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let server = AIEnvMCPServer(
            rulesetManager: RulesetManager(storageDirectory: rulesetDir),
            scanner: ScannerService(homeDirectory: home),
            snapshotService: SnapshotService(homeDirectory: home),
            backupRoot: backupRoot
        )

        // Create a redacted snapshot while the secrets exist on disk
        let createReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"aienv_create_snapshot","arguments":{"label":"redacted-diff-check","secretMode":"redacted"}}}"#
        let createResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(createReq)))
        let createText = try XCTUnwrap(createResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        let snapId = try XCTUnwrap(try JSONCodec.parse(createText).value(atKeyPath: "id")?.stringValue)

        // Diff the redacted snapshot via MCP
        let diffReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"aienv_diff_snapshot","arguments":{"snapshotId":""# + snapId + #""}}}"#
        let diffResp = try JSONCodec.parse(try XCTUnwrap(server.handleRequestLine(diffReq)))
        let diffText = try XCTUnwrap(diffResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)

        XCTAssertFalse(diffText.contains(rawJSONSecret), "aienv_diff_snapshot leaked raw JSON secret in diffPreview for redacted snapshot")
        XCTAssertFalse(diffText.contains(rawPlainSecret), "aienv_diff_snapshot leaked raw TOML secret in diffPreview for redacted snapshot")

        // Diff the redacted snapshot via CLI
        let (cliExit, cliOut) = server.executeCLI(arguments: ["diff", snapId])
        XCTAssertEqual(cliExit, 0)
        XCTAssertFalse(cliOut.contains(rawJSONSecret), "--cli diff leaked raw JSON secret in diffPreview for redacted snapshot")
        XCTAssertFalse(cliOut.contains(rawPlainSecret), "--cli diff leaked raw TOML secret in diffPreview for redacted snapshot")
    }

    func testProjectHarnessPayloadRedactsStatusAndGoalCommands() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-mcp-proj-redact-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let projDir = home.appendingPathComponent("Projects/secret-toml-proj", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: projDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let rawSecret = "sk-proj-tomlUnquotedStatusLeak9988"
        try "api_key = \(rawSecret)\n".write(
            to: projDir.appendingPathComponent(".codex/config.toml"),
            atomically: true,
            encoding: .utf8
        )

        let registry = ProjectRegistryService(homeDirectory: home)
        let cmdSecret = "sk-proj-verifyCommandSecret1122"
        try registry.saveGoalProfile(ProjectGoalProfile(
            projectPath: projDir.path,
            summary: "Verify command redaction",
            verificationCommands: ["OPENAI_API_KEY=\(cmdSecret) swift test"]
        ))

        let server = AIEnvMCPServer(
            rulesetManager: RulesetManager(storageDirectory: root.appendingPathComponent("rulesets")),
            scanner: ScannerService(homeDirectory: home),
            snapshotService: SnapshotService(homeDirectory: home),
            backupRoot: root.appendingPathComponent("backups"),
            projectRegistry: registry
        )

        let harnessPayload = try server.buildProjectHarnessPayload(projectPath: projDir.path)
        let harnessJSON = try JSONCodec.encodeString(harnessPayload, prettyPrinted: true)
        XCTAssertFalse(harnessJSON.contains(rawSecret), "buildProjectHarnessPayload leaked secret in status/parseError")

        let improvePayload = try server.buildImproveProjectPayload(projectPath: projDir.path, apply: false)
        let improveJSON = try JSONCodec.encodeString(improvePayload, prettyPrinted: true)
        XCTAssertFalse(improveJSON.contains(cmdSecret), "buildImproveProjectPayload leaked secret in verificationCommands")
    }
}
