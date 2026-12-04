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
        XCTAssertEqual(tools.count, 8)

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
        XCTAssertEqual(resList.value(atKeyPath: "result.resources")?.arrayValue?.count, 6)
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
}
