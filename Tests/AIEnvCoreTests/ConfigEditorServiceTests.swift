import XCTest
@testable import AIEnvCore

final class ConfigEditorServiceTests: XCTestCase {
    func testAtomicSaveCreatesPreEditBackupAndMCPCopyAcrossJSONAndTOML() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-editor-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let editBackupDir = root.appendingPathComponent("edit-backups", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Setup Claude Code (~/.claude.json) & Codex (~/.codex/config.toml)
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try "{\"model\":\"claude-opus-5\"}\n".write(
            to: home.appendingPathComponent(".claude/settings.json"),
            atomically: true,
            encoding: .utf8
        )
        try """
        {
          "mcpServers": {
            "context7": {
              "command": "npx",
              "args": ["-y", "@upstash/context7-mcp"]
            }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try """
        # Keep this header comment
        model = "gpt-5.4"
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let editor = ConfigEditorService(defaultEditBackupDirectory: editBackupDir)

        let scan1 = scanner.scan(ruleset: effective)
        let claudeTool = scan1.tools.first { $0.id == "claude-code" }!
        let codexTool = scan1.tools.first { $0.id == "codex" }!

        // Test save with pre-edit backup
        let settingsItem = claudeTool.item(withId: "settings")!
        try editor.save(text: "{\n  \"model\": \"claude-haiku-5-5\"\n}\n", to: settingsItem)
        let backups = try fm.contentsOfDirectory(at: editBackupDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)

        // Test copying context7 MCP from Claude Code -> Codex TOML
        let context7Entry = scan1.mcpServers.first { $0.name == "context7" && $0.toolId == "claude-code" }!
        let codexExtractor = codexTool.rule.mcpExtractors.first!
        try editor.copyMCPServer(context7Entry, to: codexTool, targetExtractor: codexExtractor)

        let codexText = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        XCTAssertTrue(codexText.contains("# Keep this header comment"))
        let codexParsed = try TOMLCodec.parse(codexText)
        XCTAssertEqual(codexParsed.value(atKeyPath: "mcp_servers.context7.command")?.stringValue, "npx")

        // Test deleting MCP server from Codex
        try editor.deleteMCPServer(named: "context7", from: codexTool, extractor: codexExtractor)
        let afterDelete = try TOMLCodec.parse(String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8))
        XCTAssertNil(afterDelete.value(atKeyPath: "mcp_servers.context7"))
    }
}
