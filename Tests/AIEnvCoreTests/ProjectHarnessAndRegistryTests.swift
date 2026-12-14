import XCTest
@testable import AIEnvCore

final class ProjectHarnessAndRegistryTests: XCTestCase {
    private func makeSandbox() throws -> (
        root: URL,
        home: URL,
        workspace: URL,
        rulesetDir: URL,
        registry: ProjectRegistryService
    ) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-proj-r2-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let workspace = home.appendingPathComponent("Projects", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)

        // Global user baseline (~/.claude/settings.json, ~/.claude.json, ~/.agents/skills/shared-skill)
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try """
        {
          "model": "claude-opus-5",
          "effortLevel": "high"
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        let globalSkillDir = home.appendingPathComponent(".agents/skills/shared-skill", isDirectory: true)
        try fm.createDirectory(at: globalSkillDir, withIntermediateDirectories: true)
        try "# Shared Skill\n".write(to: globalSkillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let claudeSkills = home.appendingPathComponent(".claude/skills", isDirectory: true)
        try fm.createDirectory(at: claudeSkills, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: claudeSkills.appendingPathComponent("shared-skill").path,
            withDestinationPath: "../../.agents/skills/shared-skill"
        )

        let registry = ProjectRegistryService(homeDirectory: home)
        return (root, home, workspace, rulesetDir, registry)
    }

    func testCompletePartialEmptyAndMalformedProjectFixtures() throws {
        let (root, home, workspace, rulesetDir, registry) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        // 1. Complete fixture
        let completeDir = workspace.appendingPathComponent("complete-app", isDirectory: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".claude/skills/local-skill"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".claude/hooks"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".vscode"), withIntermediateDirectories: true)

        try "# Complete App\nRun `swift test`.\n".write(to: completeDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        try "# Shared Agents\nRun `swift build`.\n".write(to: completeDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try """
        {
          "mcpServers": {
            "github-mcp-server": {
              "command": "/usr/bin/true",
              "args": ["--proj"],
              "env": { "GITHUB_TOKEN": "${GITHUB_TOKEN}" }
            }
          }
        }
        """.write(to: completeDir.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)

        // Dual-purpose file (.claude/settings.json provides both settings overrides and MCP server)
        try """
        {
          "model": "claude-sonnet-5",
          "mcpServers": {
            "settings-mcp": {
              "command": "/usr/bin/true"
            }
          }
        }
        """.write(to: completeDir.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        try "# Skill\n".write(to: completeDir.appendingPathComponent(".claude/skills/local-skill/SKILL.md"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexit 0\n".write(to: completeDir.appendingPathComponent(".claude/hooks/pre.sh"), atomically: true, encoding: .utf8)

        try """
        model = "gpt-5.4"
        approval_policy = "on-request"

        [mcp_servers.codex-mcp]
        command = "/usr/bin/true"
        """.write(to: completeDir.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        try """
        {
          "mcpServers": {
            "cursor-mcp": { "command": "/usr/bin/true" }
          }
        }
        """.write(to: completeDir.appendingPathComponent(".cursor/mcp.json"), atomically: true, encoding: .utf8)

        try """
        {
          // JSONC settings in VS Code
          "editor.tabSize": 4,
        }
        """.write(to: completeDir.appendingPathComponent(".vscode/settings.json"), atomically: true, encoding: .utf8)

        // 2. Partial fixture (AGENTS.md + .cursor/rules/style.mdc only)
        let partialDir = workspace.appendingPathComponent("partial-app", isDirectory: true)
        try fm.createDirectory(at: partialDir.appendingPathComponent(".cursor/rules"), withIntermediateDirectories: true)
        try "# Partial Agents\nUse swift test.\n".write(to: partialDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try "---\ndescription: Style\n---\nKeep it clean.\n".write(
            to: partialDir.appendingPathComponent(".cursor/rules/style.mdc"),
            atomically: true,
            encoding: .utf8
        )

        // 3. Empty fixture (outside workspace, manually registered, zero harness files)
        let emptyDir = root.appendingPathComponent("empty-manual-project", isDirectory: true)
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try registry.registerProject(at: emptyDir)

        // 4. Malformed / broken fixture
        let brokenDir = workspace.appendingPathComponent("broken-app", isDirectory: true)
        try fm.createDirectory(at: brokenDir.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
        try fm.createDirectory(at: brokenDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createDirectory(at: brokenDir.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
        try "{ invalid json ".write(to: brokenDir.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        try "model = \"unterminated\n".write(to: brokenDir.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try "model: gpt-5\n\tbad_tab: true\n".write(to: brokenDir.appendingPathComponent(".aider.conf.yml"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: brokenDir.appendingPathComponent(".claude/skills/dead").path,
            withDestinationPath: "./does-not-exist"
        )
        try fm.createSymbolicLink(
            atPath: brokenDir.appendingPathComponent(".windsurfrules").path,
            withDestinationPath: "./missing-windsurf-rules.md"
        )
        try """
        {
          "mcpServers": {
            "missing-bin-mcp": {
              "command": "/nonexistent/bin/missing-mcp"
            }
          }
        }
        """.write(to: brokenDir.appendingPathComponent(".cursor/mcp.json"), atomically: true, encoding: .utf8)

        // 5. User ~/.claude.json with global conflicting MCP + stale registered project path
        let staleDir = root.appendingPathComponent("deleted-stale-project", isDirectory: true)
        try """
        {
          "mcpServers": {
            "github-mcp-server": {
              "command": "/usr/bin/true",
              "args": ["--user"]
            }
          },
          "projects": {
            "\(staleDir.path)": {}
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let userScanner = ScannerService(homeDirectory: home)
        let userScan = userScanner.scan(ruleset: try rm.loadEffectiveRuleset())

        let projectScanner = ProjectScopeScanner(homeDirectory: home)
        let result = projectScanner.scan(
            userScan: userScan,
            workspaceRoots: [workspace.path],
            registry: registry.load()
        )

        // Verify Complete project
        let complete = try XCTUnwrap(result.projects.first { $0.name == "complete-app" })
        XCTAssertTrue(complete.directoryExists)
        XCTAssertFalse(complete.isHarnessEmpty)
        XCTAssertTrue(complete.detectedToolIds.contains("claude-code"))
        XCTAssertTrue(complete.detectedToolIds.contains("codex"))
        XCTAssertTrue(complete.detectedToolIds.contains("cursor"))
        XCTAssertTrue(complete.detectedToolIds.contains("vscode-mcp"))
        // Unique ProjectConfigItem.id invariant (even for dual-purpose files)
        let uniqueIds = Set(complete.items.map(\.id))
        XCTAssertEqual(uniqueIds.count, complete.items.count)
        // JSONC allowed on .vscode/settings.json and propagated into toScannedItem()
        let vscodeItem = try XCTUnwrap(complete.items.first { $0.relativePath == ".vscode/settings.json" })
        XCTAssertTrue(vscodeItem.allowJSONC)
        XCTAssertNil(vscodeItem.parseError)
        XCTAssertTrue(vscodeItem.toScannedItem().rule.allowJSONC)
        // Dual-purpose MCP extraction + user-vs-project conflict
        XCTAssertTrue(complete.mcpServers.contains { $0.name == "settings-mcp" })
        XCTAssertTrue(complete.mcpServers.contains { $0.name == "codex-mcp" })
        XCTAssertTrue(complete.mcpServers.contains { $0.name == "cursor-mcp" })
        XCTAssertTrue(complete.overridesUserSettings.contains { $0.keyName == "github-mcp-server" && $0.isConflict })
        XCTAssertTrue(complete.overridesUserSettings.contains { $0.keyName == "Model" && $0.projectValue == "claude-sonnet-5" && $0.isConflict })
        // Inherited global baseline populated
        XCTAssertTrue(complete.inheritedBaseline.inheritedGlobalTools.contains("claude-code"))
        XCTAssertTrue(complete.inheritedBaseline.inheritedGlobalMCPNames.contains("github-mcp-server"))
        XCTAssertTrue(complete.inheritedBaseline.inheritedGlobalSkillNames.contains("shared-skill"))

        // Verify Partial project
        let partial = try XCTUnwrap(result.projects.first { $0.name == "partial-app" })
        XCTAssertTrue(partial.directoryExists)
        XCTAssertFalse(partial.isHarnessEmpty)
        XCTAssertEqual(Set(partial.detectedToolIds), ["codex", "cursor"])
        XCTAssertTrue(partial.diagnostics.isEmpty)
        XCTAssertTrue(partial.mcpServers.isEmpty)

        // Verify Empty manually registered project
        let empty = try XCTUnwrap(result.projects.first { $0.name == "empty-manual-project" })
        XCTAssertTrue(empty.directoryExists)
        XCTAssertTrue(empty.isHarnessEmpty)
        XCTAssertEqual(empty.registrationSources, [.manual])
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertTrue(empty.diagnostics.isEmpty)

        // Verify Malformed / Broken project isolates errors per item without crashing
        let broken = try XCTUnwrap(result.projects.first { $0.name == "broken-app" })
        XCTAssertTrue(broken.directoryExists)
        XCTAssertTrue(broken.hasConflictsOrErrors)
        let brokenMCPItem = try XCTUnwrap(broken.items.first { $0.relativePath == ".mcp.json" })
        let brokenTOMLItem = try XCTUnwrap(broken.items.first { $0.relativePath == ".codex/config.toml" })
        let brokenYAMLItem = try XCTUnwrap(broken.items.first { $0.relativePath == ".aider.conf.yml" })
        let brokenWindsurfItem = try XCTUnwrap(broken.items.first { $0.relativePath == ".windsurfrules" })
        let validCursorMCP = try XCTUnwrap(broken.items.first { $0.relativePath == ".cursor/mcp.json" })

        if case .malformed = brokenMCPItem.componentStatus {} else { XCTFail("Expected .malformed for .mcp.json") }
        if case .malformed = brokenTOMLItem.componentStatus {} else { XCTFail("Expected .malformed for .codex/config.toml") }
        if case .malformed = brokenYAMLItem.componentStatus {} else { XCTFail("Expected .malformed for .aider.conf.yml") }
        if case .brokenSymlink = brokenWindsurfItem.componentStatus {} else { XCTFail("Expected .brokenSymlink for .windsurfrules") }
        XCTAssertEqual(validCursorMCP.componentStatus, .valid)

        XCTAssertTrue(broken.diagnostics.contains { $0.kind == .brokenSymlink && $0.assetName == "dead" })
        XCTAssertTrue(broken.diagnostics.contains { $0.kind == .brokenMCPCommand && $0.mcpServerName == "missing-bin-mcp" })

        // Verify Stale project entry
        let stale = try XCTUnwrap(result.staleProjects.first { $0.name == "deleted-stale-project" })
        XCTAssertFalse(stale.directoryExists)
        XCTAssertTrue(stale.diagnostics.contains { $0.kind == .staleProjectEntry })
    }

    func testProjectRegistryPersistenceHideUnhideAndGoalProfiles() throws {
        let (root, home, workspace, rulesetDir, registry) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let wsProj = workspace.appendingPathComponent("ws-proj", isDirectory: true)
        try fm.createDirectory(at: wsProj, withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\n".write(to: wsProj.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let manualProj = root.appendingPathComponent("pinned-proj", isDirectory: true)
        try fm.createDirectory(at: manualProj, withIntermediateDirectories: true)

        try registry.registerProject(at: manualProj)
        let profile = ProjectGoalProfile(
            projectPath: manualProj.path,
            preset: .cliLibrary,
            summary: "Pinned CLI project",
            primaryStacks: ["Swift"],
            verificationCommands: ["swift test"],
            priorityGoals: ["Keep CLI fast"],
            constraints: ["No hardcoded secrets"],
            targetTools: ["claude-code", "codex"]
        )
        try registry.saveGoalProfile(profile)

        // Reload with a brand-new ProjectRegistryService pointing to same homeDirectory
        let reloadedRegistry = ProjectRegistryService(homeDirectory: home)
        let loadedData = reloadedRegistry.load()
        XCTAssertTrue(loadedData.registeredPaths.contains(manualProj.standardizedFileURL.path))
        XCTAssertEqual(reloadedRegistry.goalProfile(for: manualProj.path)?.summary, "Pinned CLI project")

        // Remove workspace project -> suppresses workspace discovery via hiddenPaths (non-destructive on disk)
        try reloadedRegistry.removeProject(path: wsProj.path, suppressWorkspaceDiscovery: true)
        XCTAssertTrue(fm.fileExists(atPath: wsProj.path))

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let userScan = ScannerService(homeDirectory: home).scan(ruleset: try rm.loadEffectiveRuleset())
        let projectScanner = ProjectScopeScanner(homeDirectory: home)

        let afterHide = projectScanner.scan(userScan: userScan, workspaceRoots: [workspace.path], registry: reloadedRegistry.load())
        XCTAssertFalse(afterHide.projects.contains { $0.name == "ws-proj" })
        XCTAssertTrue(afterHide.projects.contains { $0.name == "pinned-proj" })

        // Re-registering un-hides ws-proj
        try reloadedRegistry.registerProject(at: wsProj)
        let afterUnhide = projectScanner.scan(userScan: userScan, workspaceRoots: [workspace.path], registry: reloadedRegistry.load())
        XCTAssertTrue(afterUnhide.projects.contains { $0.name == "ws-proj" })
    }

    func testScannerBlocksExternalSymlinkConfigParsing() throws {
        let (root, home, workspace, rulesetDir, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let outsideSecretFile = root.appendingPathComponent("outside-secret.json")
        try #"{"mcpServers":{"leaked":{"command":"/bin/echo","env":{"SECRET":"sk-outside-leak-123456"}}}}"#
            .write(to: outsideSecretFile, atomically: true, encoding: .utf8)

        let hubConfigDir = home.appendingPathComponent(".agents/shared-configs", isDirectory: true)
        try fm.createDirectory(at: hubConfigDir, withIntermediateDirectories: true)
        let hubAllowedFile = hubConfigDir.appendingPathComponent("claude-settings.json")
        try #"{"model":"claude-opus-5"}"#.write(to: hubAllowedFile, atomically: true, encoding: .utf8)

        let projDir = workspace.appendingPathComponent("symlink-boundary-proj", isDirectory: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: projDir.appendingPathComponent(".mcp.json").path, withDestinationPath: outsideSecretFile.path)
        try fm.createSymbolicLink(atPath: projDir.appendingPathComponent(".claude/settings.json").path, withDestinationPath: hubAllowedFile.path)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let userScan = ScannerService(homeDirectory: home).scan(ruleset: try rm.loadEffectiveRuleset())
        let project = ProjectScopeScanner(homeDirectory: home).scanSingleProject(at: projDir, userScan: userScan)

        let externalMCP = try XCTUnwrap(project.items.first { $0.relativePath == ".mcp.json" })
        XCTAssertNil(externalMCP.parsedValue, "External symlink target outside project root and ~/.agents must not be parsed")
        XCTAssertNotNil(externalMCP.parseError)
        XCTAssertTrue(project.mcpServers.isEmpty)

        let hubSettings = try XCTUnwrap(project.items.first { $0.relativePath == ".claude/settings.json" })
        XCTAssertNil(hubSettings.parseError)
        XCTAssertEqual(hubSettings.parsedValue?.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
    }

    func testHiddenPathsSuppressClaudeAndCodexRegisteredProjects() throws {
        let (root, home, workspace, rulesetDir, registry) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let claudeProj = root.appendingPathComponent("claude-only-proj", isDirectory: true)
        let codexProj = root.appendingPathComponent("codex-only-proj", isDirectory: true)
        try fm.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        try fm.createDirectory(at: codexProj, withIntermediateDirectories: true)

        let claudeStd = claudeProj.standardizedFileURL.path
        let codexStd = codexProj.standardizedFileURL.path

        try """
        {
          "projects": {
            "\(claudeStd)": { "mcpServers": {} }
          }
        }
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try """
        [projects."\(codexStd)"]
        trust_level = "trusted"
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let userScan = ScannerService(homeDirectory: home).scan(ruleset: try rm.loadEffectiveRuleset())
        let projectScanner = ProjectScopeScanner(homeDirectory: home)

        let initial = projectScanner.scan(userScan: userScan, workspaceRoots: [workspace.path], registry: registry.load())
        XCTAssertTrue(initial.projects.contains { $0.path == claudeStd })
        XCTAssertTrue(initial.projects.contains { $0.path == codexStd })

        try registry.removeProject(path: claudeStd, suppressWorkspaceDiscovery: true)
        try registry.removeProject(path: codexStd, suppressWorkspaceDiscovery: true)

        let afterRemove = projectScanner.scan(userScan: userScan, workspaceRoots: [workspace.path], registry: registry.load())
        XCTAssertFalse(afterRemove.projects.contains { $0.path == claudeStd })
        XCTAssertFalse(afterRemove.projects.contains { $0.path == codexStd })
    }
}
