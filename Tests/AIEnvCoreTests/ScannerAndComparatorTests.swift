import XCTest
@testable import AIEnvCore

final class ScannerAndComparatorTests: XCTestCase {
    private func makeSandboxHome() throws -> URL {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("aienv-scan-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        // Shared ~/.agents/skills/shared-skill
        let sharedSkill = home.appendingPathComponent(".agents/skills/shared-skill", isDirectory: true)
        try fm.createDirectory(at: sharedSkill, withIntermediateDirectories: true)
        try "# Shared Skill\n".write(to: sharedSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // Claude Code
        let claudeDir = home.appendingPathComponent(".claude/skills", isDirectory: true)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try """
        {
          "model": "claude-opus-5",
          "effortLevel": "high",
          "theme": "dark",
          "language": "korean",
          "permissions": { "defaultMode": "plan" }
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        try """
        {
          "autoUpdates": true,
          "mcpServers": {
            "github-mcp-server": { "command": "npx", "args": ["-y", "gh-mcp"] },
            "context7": { "command": "npx", "args": ["-y", "@upstash/context7"] }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try "# Claude Rules".write(to: home.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: claudeDir.appendingPathComponent("shared-skill").path,
            withDestinationPath: "../../.agents/skills/shared-skill"
        )
        // Broken symlink
        try fm.createSymbolicLink(
            atPath: claudeDir.appendingPathComponent("broken-skill").path,
            withDestinationPath: "../../.agents/skills/does-not-exist"
        )

        // Codex (intentionally different args on github-mcp-server to trigger config conflict)
        let codexDir = home.appendingPathComponent(".codex/skills", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try """
        model = "gpt-5.4"
        model_reasoning_effort = "high"
        approval_policy = "on-request"
        sandbox_mode = "workspace-write"

        [mcp_servers.github-mcp-server]
        command = "npx"
        args = ["-y", "different-gh-mcp"]
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try "# Codex Rules".write(to: home.appendingPathComponent(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: codexDir.appendingPathComponent("shared-skill").path,
            withDestinationPath: "../../.agents/skills/shared-skill"
        )

        // ChatGPT Desktop binary plist
        let prefsDir = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        try fm.createDirectory(at: prefsDir, withIntermediateDirectories: true)
        let plistData = try PlistCodec.encodeBinary(.object([
            "SUAutomaticallyUpdate": .bool(true),
            "KeyboardShortcuts_toggleLauncher": .string("Option+Space")
        ]))
        try plistData.write(to: prefsDir.appendingPathComponent("com.openai.chat.plist"))

        // Devin User settings
        let devinDir = home.appendingPathComponent("Library/Application Support/Devin/User", isDirectory: true)
        try fm.createDirectory(at: devinDir, withIntermediateDirectories: true)
        try "{}".write(to: devinDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        return home
    }

    func testScanAndCrossProviderMatrices() throws {
        let home = try makeSandboxHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let rulesetDir = home.appendingPathComponent(".ai-env-test-rulesets", isDirectory: true)
        let manager = RulesetManager(storageDirectory: rulesetDir)
        let effective = try manager.loadEffectiveRuleset()

        let scanner = ScannerService(homeDirectory: home)
        let scan = scanner.scan(ruleset: effective)

        let installedIds = Set(scan.installedTools.map(\.id))
        XCTAssertTrue(installedIds.contains("claude-code"))
        XCTAssertTrue(installedIds.contains("codex"))
        XCTAssertTrue(installedIds.contains("chatgpt-desktop"))
        XCTAssertTrue(installedIds.contains("devin"))
        XCTAssertTrue(installedIds.contains("shared-agents"))

        // Diagnostics should flag broken symlink + MCP drift on github-mcp-server
        XCTAssertTrue(scan.diagnostics.contains { $0.title.contains("Broken symlink") })
        XCTAssertTrue(scan.diagnostics.contains { $0.title.contains("MCP config drift: github-mcp-server") })

        // Settings comparison matrix
        let settingsMatrix = CrossProviderComparator.buildSettingsMatrix(from: scan)
        let modelRow = settingsMatrix.rows.first { $0.id == "model" }
        XCTAssertEqual(modelRow?.valuesByToolId["claude-code"], "claude-opus-5")
        XCTAssertEqual(modelRow?.valuesByToolId["codex"], "gpt-5.4")
        XCTAssertEqual(modelRow?.hasDifference, true)

        let effortRow = settingsMatrix.rows.first { $0.id == "reasoningEffort" }
        XCTAssertEqual(effortRow?.hasDifference, false)

        // MCP comparison matrix
        let mcpMatrix = CrossProviderComparator.buildMCPMatrix(from: scan)
        let ghRow = mcpMatrix.rows.first { $0.serverName == "github-mcp-server" }
        XCTAssertEqual(ghRow?.hasConfigConflict, true)

        let c7Row = mcpMatrix.rows.first { $0.serverName == "context7" }
        XCTAssertEqual(c7Row?.hasConfigConflict, false)
        XCTAssertEqual(c7Row?.isPartialCoverage, true)

        // Asset matrix
        let assetMatrix = CrossProviderComparator.buildAssetMatrix(from: scan)
        let sharedRow = assetMatrix.rows.first { $0.assetName == "shared-skill" }
        if case .linked = sharedRow?.cellsByToolId["claude-code"] {
            // ok
        } else {
            XCTFail("Expected symlink state for claude-code shared-skill")
        }
        let brokenRow = assetMatrix.rows.first { $0.assetName == "broken-skill" }
        if case .brokenLink = brokenRow?.cellsByToolId["claude-code"] {
            XCTAssertEqual(brokenRow?.hasDrift, true)
        } else {
            XCTFail("Expected brokenLink state for broken-skill")
        }
    }
}
