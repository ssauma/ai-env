import XCTest
@testable import AIEnvCore

final class ChangeWatcherTests: XCTestCase {
    func testConfigChangeDetectorDetectsAdditionsAndIgnoresVolatileKeys() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-watch-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try """
        { "model": "claude-opus-5" }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        try """
        {
          "cachedFeatureFlags": { "f1": true },
          "tipsHistory": { "tip1": 1 },
          "mcpServers": {
            "base-mcp": { "command": "/bin/ls", "args": [] }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let projectScanner = ProjectScopeScanner(homeDirectory: home)

        let scan1 = scanner.scan(ruleset: effective)
        let pScan1 = projectScanner.scan(userScan: scan1, workspaceRoots: [])
        let fp1 = ConfigChangeDetector.fingerprint(userScan: scan1, projectScan: pScan1)

        // 1. Mutate ONLY volatile keys -> must produce 0 changes!
        try """
        {
          "cachedFeatureFlags": { "f1": false, "f2": true },
          "tipsHistory": { "tip1": 99 },
          "mcpServers": {
            "base-mcp": { "command": "/bin/ls", "args": [] }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let scan2 = scanner.scan(ruleset: effective)
        let pScan2 = projectScanner.scan(userScan: scan2, workspaceRoots: [])
        let fp2 = ConfigChangeDetector.fingerprint(userScan: scan2, projectScan: pScan2)
        let volatileDiffs = ConfigChangeDetector.diff(previous: fp1, current: fp2)
        XCTAssertTrue(volatileDiffs.isEmpty, "Volatile keys churn should not trigger config change alerts")

        // 2. Add a new MCP server, a new skill, and modify settings.json -> must detect all three!
        try """
        {
          "cachedFeatureFlags": { "f1": false },
          "mcpServers": {
            "base-mcp": { "command": "/bin/ls", "args": [] },
            "new-added-mcp": { "command": "/bin/echo", "args": ["hi"] }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        try """
        { "model": "claude-sonnet-5" }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        let newSkillDir = home.appendingPathComponent(".claude/skills/brand-new-skill", isDirectory: true)
        try fm.createDirectory(at: newSkillDir, withIntermediateDirectories: true)
        try "# Brand New Skill".write(to: newSkillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let scan3 = scanner.scan(ruleset: effective)
        let pScan3 = projectScanner.scan(userScan: scan3, workspaceRoots: [])
        let fp3 = ConfigChangeDetector.fingerprint(userScan: scan3, projectScan: pScan3)
        let realDiffs = ConfigChangeDetector.diff(previous: fp2, current: fp3)

        XCTAssertTrue(realDiffs.contains { $0.changeType == .added && $0.category == .mcpServer && $0.name == "new-added-mcp" })
        XCTAssertTrue(realDiffs.contains { $0.changeType == .added && $0.category == .skill && $0.name == "brand-new-skill" })
        XCTAssertTrue(realDiffs.contains { $0.changeType == .modified && $0.category == .settings })

        let notes = ConfigChangeDetector.buildAssessmentNotes(for: realDiffs)
        XCTAssertTrue(notes.contains("new-added-mcp"))
        XCTAssertTrue(notes.contains("brand-new-skill"))
    }

    func testConfigFileWatcherIgnoreRules() {
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/proj/.git/index"))
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/proj/node_modules/pkg/index.js"))
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.claude/todos/abc.json"))
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.claude/telemetry/events.json"))
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.ai-env/edit-backups/a.json"))
        XCTAssertTrue(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.claude/.DS_Store"))

        XCTAssertFalse(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.claude/settings.json"))
        XCTAssertFalse(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.claude.json"))
        XCTAssertFalse(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/home/.agents/skills/new-skill/SKILL.md"))
        XCTAssertFalse(ConfigFileWatcher.shouldIgnoreEvent(path: "/tmp/proj/.mcp.json"))
    }
}
