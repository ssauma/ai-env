import XCTest
@testable import AIEnvCore

final class RulesetManagerTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aienv-ruleset-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBundledRulesetLoads22ToolsAndValidSchema() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = RulesetManager(storageDirectory: dir)
        let bundled = try manager.loadBundledRuleset()
        XCTAssertEqual(bundled.schemaVersion, Ruleset.supportedSchemaVersion)
        XCTAssertEqual(bundled.rulesetVersion, "1.0.0")
        XCTAssertGreaterThanOrEqual(bundled.tools.count, 22)

        let ids = Set(bundled.tools.map(\.id))
        XCTAssertTrue(ids.contains("claude-code"))
        XCTAssertTrue(ids.contains("codex"))
        XCTAssertTrue(ids.contains("chatgpt-desktop"))
        XCTAssertTrue(ids.contains("devin"))
        XCTAssertTrue(ids.contains("antigravity"))
        XCTAssertTrue(ids.contains("lm-studio"))
    }

    func testThreeLayerMergeUpdateAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = RulesetManager(storageDirectory: dir)

        // Apply user overrides
        let customTool = ToolRule(
            id: "my-custom-ai",
            name: "My Custom AI",
            provider: "Custom",
            category: .cliAgent,
            detectPaths: ["~/.my-custom"],
            items: [ConfigItemRule(id: "cfg", label: "Config", path: "~/.my-custom/config.json", kind: .settings, format: .json)]
        )
        try manager.saveUserOverrides(UserRulesetOverrides(
            disabledToolIds: ["ollama"],
            customTools: [customTool]
        ))

        let effective1 = try manager.loadEffectiveRuleset()
        XCTAssertEqual(effective1.tools.first(where: { $0.id == "ollama" })?.enabled, false)
        XCTAssertNotNil(effective1.tools.first(where: { $0.id == "my-custom-ai" }))

        // Install an updated ruleset v1.1.0
        var bundled = try manager.loadBundledRuleset()
        let extraTool = ToolRule(
            id: "new-provider",
            name: "New Provider",
            provider: "NewCo",
            category: .cliAgent,
            detectPaths: ["~/.newco"],
            items: [ConfigItemRule(id: "settings", label: "Settings", path: "~/.newco/settings.json", kind: .settings, format: .json)]
        )
        let updatedRuleset = Ruleset(
            schemaVersion: 1,
            rulesetVersion: "1.1.0",
            updatedAt: "2026-12-05T00:00:00Z",
            tools: bundled.tools + [extraTool]
        )
        let encoder = JSONEncoder()
        let updateData = try encoder.encode(updatedRuleset)

        let preview = try manager.previewUpdate(from: updateData)
        XCTAssertTrue(preview.isUpgrade)
        XCTAssertEqual(preview.addedTools, ["New Provider"])

        try manager.installRuleset(data: updateData, sourceURL: "https://example.com/ruleset.json")
        let effective2 = try manager.loadEffectiveRuleset()
        XCTAssertEqual(effective2.activeVersion, "1.1.0")
        // User overrides must survive upgrade
        XCTAssertEqual(effective2.tools.first(where: { $0.id == "ollama" })?.enabled, false)
        XCTAssertNotNil(effective2.tools.first(where: { $0.id == "my-custom-ai" }))
        XCTAssertNotNil(effective2.tools.first(where: { $0.id == "new-provider" }))

        // Rollback to v1.0.0 from history
        let history = manager.listHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].version, "1.0.0")
        try manager.rollback(to: history[0])

        let effective3 = try manager.loadEffectiveRuleset()
        XCTAssertEqual(effective3.activeVersion, "1.0.0")
        XCTAssertTrue(effective3.isPinned)
        XCTAssertNil(effective3.tools.first(where: { $0.id == "new-provider" }))

        bundled = try manager.loadBundledRuleset()
        XCTAssertEqual(effective3.bundledVersion, bundled.rulesetVersion)
    }
}
