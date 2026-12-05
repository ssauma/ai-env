import XCTest
@testable import AIEnvCore

final class DiagnosticRepairAndUpdateTests: XCTestCase {
    func testJSONCStrippingPreservesURLStringsAndHandlesCommentsAndTrailingCommas() throws {
        let jsonc = """
        // Leading file comment
        [
          {
            "key": "cmd+i", // inline comment
            "url": "https://example.com/a/*not-a-comment*/",
            /* multi-line
               block comment */
            "args": ["--flag",],
          },
        ]
        """

        let stripped = JSONCodec.stripJSONC(jsonc)
        let parsed = try JSONCodec.parse(stripped, allowJSONC: false)
        let arr = try XCTUnwrap(parsed.arrayValue)
        XCTAssertEqual(arr.count, 1)
        XCTAssertEqual(arr[0].value(atKeyPath: "key")?.stringValue, "cmd+i")
        XCTAssertEqual(arr[0].value(atKeyPath: "url")?.stringValue, "https://example.com/a/*not-a-comment*/")
    }

    func testScannerAllowsJSONCForIDEsAndDetectsRepairsForBrokenSymlinkStrictJSONAndMCPDrift() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-repair-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        let editBackupDir = root.appendingPathComponent("edit-backups", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Cursor IDE keybindings.json with JSONC comments -> should NOT produce parseError
        let cursorUserDir = home.appendingPathComponent("Library/Application Support/Cursor/User", isDirectory: true)
        try fm.createDirectory(at: cursorUserDir, withIntermediateDirectories: true)
        try """
        // Place your key bindings in this file
        [
          { "key": "cmd+i", "command": "composerMode.agent" }
        ]
        """.write(to: cursorUserDir.appendingPathComponent("keybindings.json"), atomically: true, encoding: .utf8)

        // 2. Shared skill + broken symlink in ~/.claude/skills + non-broken candidate in ~/.agents/skills
        let sharedSkill = home.appendingPathComponent(".agents/skills/my-skill", isDirectory: true)
        try fm.createDirectory(at: sharedSkill, withIntermediateDirectories: true)
        try "# Skill".write(to: sharedSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let claudeSkillsDir = home.appendingPathComponent(".claude/skills", isDirectory: true)
        try fm.createDirectory(at: claudeSkillsDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: claudeSkillsDir.appendingPathComponent("my-skill").path,
            withDestinationPath: "/nonexistent/old/path/my-skill"
        )
        try fm.createSymbolicLink(
            atPath: claudeSkillsDir.appendingPathComponent("orphan-skill").path,
            withDestinationPath: "/nonexistent/orphan-skill"
        )

        // 3. Claude settings.json with comment -> strict JSON parseError recoverable by stripJSONC
        try """
        // Comment not valid in strict JSON
        {
          "model": "claude-opus-5",
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        // 4. MCP drift between Claude Code and Codex
        try """
        {
          "mcpServers": {
            "github-mcp-server": {
              "command": "npx",
              "args": ["-y", "new-gh-mcp"]
            }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try """
        model = "gpt-5.4"

        [mcp_servers.github-mcp-server]
        command = "npx"
        args = ["-y", "old-gh-mcp"]
        disabled = true
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let editor = ConfigEditorService(defaultEditBackupDirectory: editBackupDir)
        let repair = DiagnosticRepairService(homeDirectory: home)

        let scan1 = scanner.scan(ruleset: effective)

        // Cursor JSONC keybindings should NOT appear as a parse error
        XCTAssertFalse(scan1.diagnostics.contains { $0.toolId == "cursor" && $0.kind == .parseError })

        // Verify relink broken symlink fix
        let relinkIssue = try XCTUnwrap(scan1.diagnostics.first { $0.kind == .brokenSymlink && ($0.path?.hasSuffix("my-skill") == true) })
        let relinkAnalysis = repair.analyze(issue: relinkIssue, scan: scan1)
        let relinkFix = try XCTUnwrap(relinkAnalysis.proposedFixes.first {
            if case .relinkSymlink = $0.action { return true }
            return false
        })
        _ = try repair.applyFix(relinkFix, scan: scan1, editor: editor)
        let repairedSym = PathUtilities.inspectSymlink(at: claudeSkillsDir.appendingPathComponent("my-skill"))
        XCTAssertTrue(repairedSym.isSymlink)
        XCTAssertFalse(repairedSym.isBroken)
        XCTAssertEqual(repairedSym.target, "../../.agents/skills/my-skill")

        // Verify remove broken symlink fix
        let orphanIssue = try XCTUnwrap(scan1.diagnostics.first { $0.kind == .brokenSymlink && ($0.path?.hasSuffix("orphan-skill") == true) })
        let orphanAnalysis = repair.analyze(issue: orphanIssue, scan: scan1)
        let removeFix = try XCTUnwrap(orphanAnalysis.proposedFixes.first {
            if case .removeBrokenSymlink = $0.action { return true }
            return false
        })
        _ = try repair.applyFix(removeFix, scan: scan1, editor: editor)
        XCTAssertFalse(PathUtilities.entryExists(at: claudeSkillsDir.appendingPathComponent("orphan-skill")))

        // Refuse removing a non-symlink file
        let fakeNonSymlinkFix = DiagnosticFixOption(
            title: "Bad",
            description: "Should fail",
            isDestructive: true,
            action: .removeBrokenSymlink(path: "~/.claude/settings.json")
        )
        XCTAssertThrowsError(try repair.applyFix(fakeNonSymlinkFix, scan: scan1, editor: editor))

        // Verify strict JSON auto-normalization fix
        let parseIssue = try XCTUnwrap(scan1.diagnostics.first { $0.kind == .parseError && $0.toolId == "claude-code" })
        let parseAnalysis = repair.analyze(issue: parseIssue, scan: scan1)
        let jsonFix = try XCTUnwrap(parseAnalysis.proposedFixes.first {
            if case .replaceFileContent = $0.action { return true }
            return false
        })
        _ = try repair.applyFix(jsonFix, scan: scan1, editor: editor)
        let parsedClaude = try JSONCodec.parse(Data(contentsOf: home.appendingPathComponent(".claude/settings.json")))
        XCTAssertEqual(parsedClaude.value(atKeyPath: "model")?.stringValue, "claude-opus-5")

        // Verify MCP drift sync fix (Claude Code -> Codex)
        let driftIssue = try XCTUnwrap(scan1.diagnostics.first { $0.kind == .mcpDrift && $0.mcpServerName == "github-mcp-server" })
        let driftAnalysis = repair.analyze(issue: driftIssue, scan: scan1)
        let syncFix = try XCTUnwrap(driftAnalysis.proposedFixes.first {
            if case let .syncMCPServer(_, sourceToolId, _) = $0.action {
                return sourceToolId == "claude-code"
            }
            return false
        })
        _ = try repair.applyFix(syncFix, scan: scan1, editor: editor)

        let scanAfter = scanner.scan(ruleset: effective)
        XCTAssertFalse(scanAfter.diagnostics.contains { $0.kind == .mcpDrift && $0.mcpServerName == "github-mcp-server" })
    }

    func testAppUpdateServiceChecksRemoteSHAWithMockShellRunner() async throws {
        let installedOld = InstalledAppVersionInfo(
            version: "1.0.0",
            shortCommit: "1111111",
            fullCommit: "1111111111111111111111111111111111111111",
            repoURL: "https://github.com/ssauma/ai-env.git",
            repoSlug: "ssauma/ai-env",
            bundlePath: "/Applications/AIEnv.app",
            isInstalledInApplications: true
        )

        let updateAvailableService = AppUpdateService(shellRunner: { executable, _, _, _ in
            if executable.hasSuffix("git") {
                return CLIProcessOutput(
                    exitCode: 0,
                    stdout: "2222222222222222222222222222222222222222\trefs/heads/main\n",
                    stderr: ""
                )
            }
            return CLIProcessOutput(exitCode: 1, stdout: "", stderr: "")
        })

        let res1 = await updateAvailableService.checkForUpdates(installed: installedOld)
        XCTAssertEqual(res1.state, .updateAvailable)
        XCTAssertEqual(res1.latestShortCommit, "2222222")

        let installedCurrent = InstalledAppVersionInfo(
            version: "1.0.0",
            shortCommit: "2222222",
            fullCommit: "2222222222222222222222222222222222222222",
            repoURL: "https://github.com/ssauma/ai-env.git",
            repoSlug: "ssauma/ai-env",
            bundlePath: "/Applications/AIEnv.app",
            isInstalledInApplications: true
        )

        let res2 = await updateAvailableService.checkForUpdates(installed: installedCurrent)
        XCTAssertEqual(res2.state, .upToDate)
    }
}
