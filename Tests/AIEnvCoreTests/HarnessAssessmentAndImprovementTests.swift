import XCTest
@testable import AIEnvCore

final class HarnessAssessmentAndImprovementTests: XCTestCase {
    private func makeSandbox() throws -> (
        root: URL,
        home: URL,
        rulesetDir: URL,
        userScan: ScanResult
    ) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-r3r4-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try "{\"model\":\"claude-opus-5\"}\n".write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        try "model = \"gpt-5.4\"\n".write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let userScan = ScannerService(homeDirectory: home).scan(ruleset: try rm.loadEffectiveRuleset())
        return (root, home, rulesetDir, userScan)
    }

    func testAssessmentAcrossCompletePartialEmptyAndSecretBrokenFixtures() throws {
        let (root, home, _, userScan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let projectScanner = ProjectScopeScanner(homeDirectory: home)
        let assessor = HarnessAssessmentService(homeDirectory: home)
        let goalInfer = HarnessGoalInferenceService()

        // 1. Complete clean Swift fixture
        let completeDir = root.appendingPathComponent("complete-swift", isDirectory: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: completeDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\n".write(to: completeDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try ".claude/settings.local.json\nCLAUDE.local.md\n.env\n".write(to: completeDir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let sharedDoc = """
        # Complete Swift App
        Verify with `swift build` and `swift test`.
        Constraints:
        - Never commit hardcoded API keys, tokens, or credentials; use environment variables.
        - Run project verification commands after changes and report real results.
        """
        try sharedDoc.write(to: completeDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: completeDir.appendingPathComponent("CLAUDE.md").path,
            withDestinationPath: "AGENTS.md"
        )
        try "approval_policy = \"on-request\"\nsandbox_mode = \"workspace-write\"\n".write(
            to: completeDir.appendingPathComponent(".codex/config.toml"),
            atomically: true,
            encoding: .utf8
        )

        let completeProj = projectScanner.scanSingleProject(at: completeDir, userScan: userScan)
        let completeProfile = goalInfer.inferGoalProfile(for: completeProj)
        let completeAssessment = assessor.assess(project: completeProj, userScan: userScan, goalProfile: completeProfile)
        XCTAssertEqual(completeAssessment.healthStatus, .healthy)
        XCTAssertGreaterThanOrEqual(completeAssessment.overallScore, 90)
        XCTAssertEqual(completeAssessment.criticalCount, 0)

        // 2. Partial fixture (AGENTS.md stub without verification commands on Package.swift repo)
        let partialDir = root.appendingPathComponent("partial-swift", isDirectory: true)
        try fm.createDirectory(at: partialDir, withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\n".write(to: partialDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "# Stub\n".write(to: partialDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        let partialProj = projectScanner.scanSingleProject(at: partialDir, userScan: userScan)
        let partialAssessment = assessor.assess(project: partialProj, userScan: userScan)
        XCTAssertNotEqual(partialAssessment.healthStatus, .empty)
        XCTAssertTrue(partialAssessment.findings.contains { $0.category == .instructions && $0.targetRelativePath == "AGENTS.md" })
        XCTAssertTrue(partialAssessment.findings.contains { $0.category == .goalAlignment && $0.targetRelativePath == "Package.swift" })

        // 3. Empty fixture
        let emptyDir = root.appendingPathComponent("empty-proj", isDirectory: true)
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyProj = projectScanner.scanSingleProject(at: emptyDir, userScan: userScan)
        let emptyAssessment = assessor.assess(project: emptyProj, userScan: userScan)
        XCTAssertEqual(emptyAssessment.healthStatus, .empty)
        XCTAssertTrue(emptyAssessment.findings.contains { $0.category == .instructions })
        XCTAssertFalse(emptyAssessment.findings.isEmpty)

        // 4. Malformed + Secret-leaking + Permissive + Missing .gitignore fixture
        let riskyDir = root.appendingPathComponent("risky-proj", isDirectory: true)
        try fm.createDirectory(at: riskyDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: riskyDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: riskyDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let rawToken = "ghp_superSecretLeakToken987654321"
        let rawOpenAI = "sk-proj-rawSecretKeyValue987654321"
        try """
        {
          // JSONC in strict .claude/settings.json
          "env": {
            "OPENAI_API_KEY": "\(rawOpenAI)"
          },
        }
        """.write(to: riskyDir.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        try """
        {
          "mcpServers": {
            "gh": {
              "command": "/nonexistent/mcp-bin",
              "env": { "GITHUB_TOKEN": "\(rawToken)" }
            }
          }
        }
        """.write(to: riskyDir.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        try "approval_policy = \"never\"\nsandbox_mode = \"danger-full-access\"\n".write(
            to: riskyDir.appendingPathComponent(".codex/config.toml"),
            atomically: true,
            encoding: .utf8
        )
        try "local note".write(to: riskyDir.appendingPathComponent("CLAUDE.local.md"), atomically: true, encoding: .utf8)

        let riskyProj = projectScanner.scanSingleProject(at: riskyDir, userScan: userScan)
        let riskyAssessment = assessor.assess(project: riskyProj, userScan: userScan)
        XCTAssertEqual(riskyAssessment.healthStatus, .critical)
        XCTAssertGreaterThan(riskyAssessment.criticalCount, 0)

        // JSONC auto-fix finding on strict .claude/settings.json
        XCTAssertTrue(riskyAssessment.findings.contains {
            $0.category == .integrity && $0.targetRelativePath == ".claude/settings.json"
        })
        // Secret finding masks raw secret value
        let mcpSecretFinding = try XCTUnwrap(riskyAssessment.findings.first {
            $0.category == .security && $0.targetRelativePath == ".mcp.json" && $0.severity == .critical
        })
        XCTAssertFalse(mcpSecretFinding.message.contains(rawToken))
        XCTAssertTrue(mcpSecretFinding.message.contains(SecretRedactor.redactedPlaceholder))
        // Permissive Codex settings
        XCTAssertTrue(riskyAssessment.findings.contains {
            $0.category == .security && $0.targetRelativePath == ".codex/config.toml"
        })
        // Broken MCP command
        XCTAssertTrue(riskyAssessment.findings.contains {
            $0.category == .mcpAndHooks
        })
        // Missing .gitignore for CLAUDE.local.md
        XCTAssertTrue(riskyAssessment.findings.contains {
            $0.category == .security && $0.targetRelativePath == "CLAUDE.local.md"
        })
        // Ensure zero raw secrets leaked anywhere in assessment findings or summary
        XCTAssertFalse(riskyAssessment.summary.contains(rawToken))
        XCTAssertFalse(riskyAssessment.summary.contains(rawOpenAI))
        for finding in riskyAssessment.findings {
            XCTAssertFalse(finding.message.contains(rawToken))
            XCTAssertFalse(finding.message.contains(rawOpenAI))
            XCTAssertFalse(finding.remediation.contains(rawToken))
        }
    }

    func testGoalInferenceAcrossSwiftNodePythonRustAndEmptyFixtures() throws {
        let (root, home, _, userScan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let scanner = ProjectScopeScanner(homeDirectory: home)
        let infer = HarnessGoalInferenceService()

        // 1. Swift macOS app
        let swiftDir = root.appendingPathComponent("swift-app", isDirectory: true)
        try fm.createDirectory(at: swiftDir, withIntermediateDirectories: true)
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "MyMacApp", platforms: [.macOS(.v14)], targets: [.executableTarget(name: "MyMacApp")])
        """.write(to: swiftDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let swiftProfile = infer.inferGoalProfile(for: scanner.scanSingleProject(at: swiftDir, userScan: userScan))
        XCTAssertEqual(swiftProfile.preset, .macOSSwiftApp)
        XCTAssertTrue(swiftProfile.primaryStacks.contains("Swift"))
        XCTAssertTrue(swiftProfile.verificationCommands.contains("swift test"))
        XCTAssertTrue(swiftProfile.verificationCommands.contains("swift build"))

        // 2. Node / TypeScript + Next.js + pnpm
        let nodeDir = root.appendingPathComponent("web-app", isDirectory: true)
        try fm.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        try "lockfileVersion: '9.0'\n".write(to: nodeDir.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        try "{}".write(to: nodeDir.appendingPathComponent("tsconfig.json"), atomically: true, encoding: .utf8)
        try """
        {
          "name": "web-app",
          "description": "Next.js portal",
          "dependencies": { "next": "15.0.0", "react": "19.0.0" },
          "scripts": { "build": "next build", "test": "vitest", "lint": "eslint .", "typecheck": "tsc --noEmit" }
        }
        """.write(to: nodeDir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let nodeProfile = infer.inferGoalProfile(for: scanner.scanSingleProject(at: nodeDir, userScan: userScan))
        XCTAssertEqual(nodeProfile.preset, .typeScriptWeb)
        XCTAssertTrue(nodeProfile.primaryStacks.contains("TypeScript"))
        XCTAssertTrue(nodeProfile.primaryStacks.contains("Next.js"))
        XCTAssertTrue(nodeProfile.verificationCommands.contains("pnpm test"))
        XCTAssertTrue(nodeProfile.verificationCommands.contains("pnpm lint"))
        XCTAssertTrue(nodeProfile.verificationCommands.contains("pnpm typecheck"))

        // 3. Python + uv
        let pyDir = root.appendingPathComponent("py-ml", isDirectory: true)
        try fm.createDirectory(at: pyDir, withIntermediateDirectories: true)
        try "".write(to: pyDir.appendingPathComponent("uv.lock"), atomically: true, encoding: .utf8)
        try """
        [project]
        name = "ml-service"
        dependencies = ["torch", "pytest", "ruff"]
        """.write(to: pyDir.appendingPathComponent("pyproject.toml"), atomically: true, encoding: .utf8)
        let pyProfile = infer.inferGoalProfile(for: scanner.scanSingleProject(at: pyDir, userScan: userScan))
        XCTAssertEqual(pyProfile.preset, .pythonML)
        XCTAssertTrue(pyProfile.primaryStacks.contains("Python"))
        XCTAssertTrue(pyProfile.verificationCommands.contains("uv run pytest"))
        XCTAssertTrue(pyProfile.verificationCommands.contains("uv run ruff check ."))

        // 4. Rust
        let rustDir = root.appendingPathComponent("rust-cli", isDirectory: true)
        try fm.createDirectory(at: rustDir, withIntermediateDirectories: true)
        try "[package]\nname = \"rust-cli\"\nversion = \"0.1.0\"\n".write(
            to: rustDir.appendingPathComponent("Cargo.toml"),
            atomically: true,
            encoding: .utf8
        )
        let rustProfile = infer.inferGoalProfile(for: scanner.scanSingleProject(at: rustDir, userScan: userScan))
        XCTAssertEqual(rustProfile.preset, .cliLibrary)
        XCTAssertTrue(rustProfile.primaryStacks.contains("Rust"))
        XCTAssertTrue(rustProfile.verificationCommands.contains("cargo test"))
        XCTAssertTrue(rustProfile.verificationCommands.contains("cargo clippy --all-targets"))

        // 5. Empty folder
        let emptyDir = root.appendingPathComponent("empty-goal", isDirectory: true)
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyProfile = infer.inferGoalProfile(for: scanner.scanSingleProject(at: emptyDir, userScan: userScan))
        XCTAssertEqual(emptyProfile.preset, .autoDetected)
        XCTAssertTrue(emptyProfile.primaryStacks.isEmpty)
        XCTAssertFalse(emptyProfile.constraints.isEmpty)
    }

    func testImprovementPlanTwoTrackPreviewNonDestructiveApplyAndRollback() throws {
        let (root, home, _, userScan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("swift-improve", isDirectory: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)

        try "// swift-tools-version: 6.0\n".write(to: projDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "DerivedData/\n".write(to: projDir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)

        let existingClaudeMD = """
        # Custom Project Notes

        ## Architecture Guardrails
        Keep `Sources/Core` free of SwiftUI imports.
        """
        try existingClaudeMD.write(to: projDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)

        let rawCodexToken = "sk-codex-secret-token-123456"
        let originalCodexTOML = """
        # Keep my Codex header comment
        model = "gpt-5.4"
        approval_policy = "never"
        sandbox_mode = "danger-full-access"

        [mcp_servers.docs]
        command = "/usr/bin/true"

        [mcp_servers.docs.env]
        DOCS_API_KEY = "\(rawCodexToken)"
        """
        try originalCodexTOML.write(to: projDir.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let rawClaudeJSONCSecret = "ghp_claudeJsoncSecretToken987654"
        try """
        {
          // comment in strict settings.json
          "model": "claude-sonnet-5",
          "env": {
            "GITHUB_TOKEN": "\(rawClaudeJSONCSecret)"
          },
        }
        """.write(to: projDir.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        // Broken symlink inside project
        try fm.createSymbolicLink(
            atPath: projDir.appendingPathComponent(".windsurfrules").path,
            withDestinationPath: "./missing-rules.md"
        )

        let projectScanner = ProjectScopeScanner(homeDirectory: home)
        let assessor = HarnessAssessmentService(homeDirectory: home)
        let infer = HarnessGoalInferenceService()
        let improver = HarnessImprovementService(homeDirectory: home)

        let project = projectScanner.scanSingleProject(at: projDir, userScan: userScan)
        var profile = infer.inferGoalProfile(for: project)
        profile.preset = .strictSecurity
        let assessment = assessor.assess(project: project, userScan: userScan, goalProfile: profile)
        let plan = improver.generatePlan(project: project, assessment: assessment, goalProfile: profile, userScan: userScan)

        // Single consolidated action per targetRelativePath
        let relPaths = plan.actions.map(\.targetRelativePath)
        XCTAssertEqual(Set(relPaths).count, relPaths.count)
        XCTAssertTrue(relPaths.contains(".codex/config.toml"))
        XCTAssertTrue(relPaths.contains(".claude/settings.json"))
        XCTAssertTrue(relPaths.contains("CLAUDE.md"))
        XCTAssertTrue(relPaths.contains("AGENTS.md"))
        XCTAssertTrue(relPaths.contains(".gitignore"))
        XCTAssertTrue(relPaths.contains(".windsurfrules"))

        // Two-track preview: never expose raw secrets in previewOriginal / previewModified / diff
        for action in plan.actions {
            XCTAssertTrue(action.validationResult.isValid, "Action \(action.targetRelativePath) invalid: \(action.validationResult.message ?? "")")
            XCTAssertFalse(action.previewOriginal.contains(rawCodexToken))
            XCTAssertFalse(action.previewModified.contains(rawCodexToken))
            XCTAssertFalse(action.diff.unifiedText.contains(rawCodexToken))
            XCTAssertFalse(action.previewOriginal.contains(rawClaudeJSONCSecret))
            XCTAssertFalse(action.previewModified.contains(rawClaudeJSONCSecret))
            XCTAssertFalse(action.diff.unifiedText.contains(rawClaudeJSONCSecret))
        }

        let selectedIds = Set(plan.actions.map(\.id))
        XCTAssertTrue(improver.validatePlan(plan, selectedActionIds: selectedIds).isEmpty)

        // Apply atomically
        let applyResult = try improver.applyPlan(plan, selectedActionIds: selectedIds)
        XCTAssertEqual(applyResult.appliedActionIds.count, plan.actions.count)

        // Verify disk outputs:
        // 1. CLAUDE.md kept user-authored section & added goal markers
        let updatedClaudeMD = try String(contentsOf: projDir.appendingPathComponent("CLAUDE.md"), encoding: .utf8)
        XCTAssertTrue(updatedClaudeMD.contains("Keep `Sources/Core` free of SwiftUI imports."))
        XCTAssertTrue(updatedClaudeMD.contains(HarnessImprovementService.goalStartMarker))
        XCTAssertTrue(updatedClaudeMD.contains("swift test"))

        // 2. AGENTS.md created cleanly
        XCTAssertTrue(fm.fileExists(atPath: projDir.appendingPathComponent("AGENTS.md").path))

        // 3. .codex/config.toml preserved comment & table, hardened policies, replaced secret with ${DOCS_API_KEY} (NOT <REDACTED>)
        let updatedCodex = try String(contentsOf: projDir.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        XCTAssertTrue(updatedCodex.contains("# Keep my Codex header comment"))
        XCTAssertFalse(updatedCodex.contains(rawCodexToken))
        XCTAssertFalse(updatedCodex.contains(SecretRedactor.redactedPlaceholder))
        let parsedCodex = try TOMLCodec.parse(updatedCodex)
        XCTAssertEqual(parsedCodex.value(atKeyPath: "approval_policy")?.stringValue, "on-request")
        XCTAssertEqual(parsedCodex.value(atKeyPath: "sandbox_mode")?.stringValue, "workspace-write")
        XCTAssertEqual(parsedCodex.value(atKeyPath: "mcp_servers.docs.env.DOCS_API_KEY")?.stringValue, "${DOCS_API_KEY}")

        // 4. .claude/settings.json converted from JSONC to strict JSON and replaced secret with ${GITHUB_TOKEN} (NOT <REDACTED>)
        let updatedClaudeJSON = try String(contentsOf: projDir.appendingPathComponent(".claude/settings.json"), encoding: .utf8)
        XCTAssertTrue(JSONCodec.validate(updatedClaudeJSON, allowJSONC: false).isValid)
        XCTAssertFalse(updatedClaudeJSON.contains(rawClaudeJSONCSecret))
        XCTAssertFalse(updatedClaudeJSON.contains(SecretRedactor.redactedPlaceholder))
        let parsedClaude = try JSONCodec.parse(updatedClaudeJSON, allowJSONC: false)
        XCTAssertEqual(parsedClaude.value(atKeyPath: "env.GITHUB_TOKEN")?.stringValue, "${GITHUB_TOKEN}")

        // 5. .gitignore preserved DerivedData/ and added local harness entries
        let updatedGitIgnore = try String(contentsOf: projDir.appendingPathComponent(".gitignore"), encoding: .utf8)
        XCTAssertTrue(updatedGitIgnore.contains("DerivedData/"))
        XCTAssertTrue(updatedGitIgnore.contains(".claude/settings.local.json"))
        XCTAssertTrue(updatedGitIgnore.contains("CLAUDE.local.md"))
        XCTAssertTrue(updatedGitIgnore.contains(".env"))

        // 6. Broken symlink removed
        XCTAssertFalse(PathUtilities.entryExists(at: projDir.appendingPathComponent(".windsurfrules")))

        // 7. Rollback restores exact pre-apply state & deletes newly created AGENTS.md
        let batches = improver.listRollbackBatches(for: projDir.path)
        XCTAssertEqual(batches.count, 1)
        let restoredCount = try improver.rollback(batches[0])
        XCTAssertEqual(restoredCount, applyResult.appliedActionIds.count)

        XCTAssertEqual(try String(contentsOf: projDir.appendingPathComponent("CLAUDE.md"), encoding: .utf8), existingClaudeMD)
        XCTAssertEqual(try String(contentsOf: projDir.appendingPathComponent(".codex/config.toml"), encoding: .utf8), originalCodexTOML)
        XCTAssertFalse(fm.fileExists(atPath: projDir.appendingPathComponent("AGENTS.md").path))
        XCTAssertTrue(PathUtilities.inspectSymlink(at: projDir.appendingPathComponent(".windsurfrules")).isBroken)
    }

    func testValidationRejectsTraversalSymlinkEscapeInvalidSyntaxRedactedAndRawSecretsAndPreservesUnrelatedSecrets() throws {
        let (root, home, _, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("guard-proj", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try "outside original".write(to: outsideDir.appendingPathComponent("target.md"), atomically: true, encoding: .utf8)

        let escapeLink = projDir.appendingPathComponent("escape.md")
        try fm.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "../outside/target.md")

        let improver = HarnessImprovementService(homeDirectory: home)
        let profile = ProjectGoalProfile(projectPath: projDir.path, summary: "Guard")

        func makePlan(with action: HarnessImprovementAction) -> HarnessImprovementPlan {
            HarnessImprovementPlan(
                projectPath: projDir.path,
                projectName: "guard-proj",
                projectURL: projDir,
                goalProfile: profile,
                actions: [action]
            )
        }

        // 1. Path traversal `..`
        let traversalAction = HarnessImprovementAction(
            title: "Escape",
            rationale: "test",
            category: .integrity,
            targetRelativePath: "../outside/target.md",
            targetURL: projDir.appendingPathComponent("../outside/target.md"),
            operation: .updateFile,
            previewOriginal: "",
            previewModified: "x",
            applyTransform: .writeInstructionMarkdown(content: "x")
        )
        XCTAssertFalse(improver.validatePlan(makePlan(with: traversalAction), selectedActionIds: [traversalAction.id]).isEmpty)

        // 2. Symlink escape
        let symlinkEscapeAction = HarnessImprovementAction(
            title: "Symlink Escape",
            rationale: "test",
            category: .integrity,
            targetRelativePath: "escape.md",
            targetURL: escapeLink,
            operation: .updateFile,
            previewOriginal: "",
            previewModified: "x",
            applyTransform: .writeInstructionMarkdown(content: "x")
        )
        XCTAssertFalse(improver.validatePlan(makePlan(with: symlinkEscapeAction), selectedActionIds: [symlinkEscapeAction.id]).isEmpty)

        // 3. Invalid JSON syntax
        let badJSONAction = HarnessImprovementAction(
            title: "Bad JSON",
            rationale: "test",
            category: .integrity,
            targetRelativePath: ".mcp.json",
            targetURL: projDir.appendingPathComponent(".mcp.json"),
            operation: .createFile,
            previewOriginal: "",
            previewModified: "{broken",
            applyTransform: .writeInstructionMarkdown(content: "{broken")
        )
        XCTAssertFalse(improver.validatePlan(makePlan(with: badJSONAction), selectedActionIds: [badJSONAction.id]).isEmpty)

        // 4. Rejects writing "<REDACTED>" into disk content
        let redactedWriteAction = HarnessImprovementAction(
            title: "Write Redacted",
            rationale: "test",
            category: .security,
            targetRelativePath: "AGENTS.md",
            targetURL: projDir.appendingPathComponent("AGENTS.md"),
            operation: .createFile,
            previewOriginal: "",
            previewModified: "API_KEY=<REDACTED>",
            applyTransform: .writeInstructionMarkdown(content: "API_KEY=<REDACTED>")
        )
        let redactedErrors = improver.validatePlan(makePlan(with: redactedWriteAction), selectedActionIds: [redactedWriteAction.id])
        XCTAssertTrue(redactedErrors.contains { $0.contains("<REDACTED>") })

        // 5. Rejects introducing raw secret token
        let rawSecretAction = HarnessImprovementAction(
            title: "Leak Secret",
            rationale: "test",
            category: .security,
            targetRelativePath: "AGENTS.md",
            targetURL: projDir.appendingPathComponent("AGENTS.md"),
            operation: .createFile,
            previewOriginal: "",
            previewModified: "ok",
            applyTransform: .writeInstructionMarkdown(content: "Use token sk-proj-newSecretToken123456")
        )
        let secretErrors = improver.validatePlan(makePlan(with: rawSecretAction), selectedActionIds: [rawSecretAction.id])
        XCTAssertFalse(secretErrors.isEmpty)

        // 6. .updateJSONSettings preserves unrelated local secret on disk
        try fm.createDirectory(at: projDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let settingsURL = projDir.appendingPathComponent(".claude/settings.json")
        try """
        {
          "model": "claude-sonnet-5",
          "env": {
            "OPENAI_API_KEY": "sk-preserve-local-secret-99999"
          }
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let updateJSONAction = HarnessImprovementAction(
            title: "Update Model",
            rationale: "test",
            category: .goalAlignment,
            targetRelativePath: ".claude/settings.json",
            targetURL: settingsURL,
            operation: .updateFile,
            previewOriginal: "",
            previewModified: "",
            applyTransform: .updateJSONSettings(updates: [
                "model": .string("claude-opus-5"),
                "env.OPENAI_API_KEY": .string(SecretRedactor.redactedPlaceholder)
            ])
        )
        let updatePlan = makePlan(with: updateJSONAction)
        XCTAssertTrue(improver.validatePlan(updatePlan, selectedActionIds: [updateJSONAction.id]).isEmpty)
        _ = try improver.applyPlan(updatePlan, selectedActionIds: [updateJSONAction.id])
        let updatedParsed = try JSONCodec.parse(Data(contentsOf: settingsURL))
        XCTAssertEqual(updatedParsed.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
        XCTAssertEqual(updatedParsed.value(atKeyPath: "env.OPENAI_API_KEY")?.stringValue, "sk-preserve-local-secret-99999")

        // 7. Mid-batch failure auto-rollback restores earlier applied file
        let lockedDir = projDir.appendingPathComponent("locked", isDirectory: true)
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        let lockedFile = lockedDir.appendingPathComponent("CLAUDE.md")
        try "# Locked\n".write(to: lockedFile, atomically: true, encoding: .utf8)
        // Make lockedDir read-only (0555) so reading lockedFile succeeds during validatePlan,
        // while atomicWrite fails creating a temp file in lockedDir during applyPlan.
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: lockedDir.path)
        defer {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: lockedDir.path)
        }

        let firstAction = HarnessImprovementAction(
            title: "Create AGENTS.md",
            rationale: "first",
            category: .goalAlignment,
            targetRelativePath: "AGENTS.md",
            targetURL: projDir.appendingPathComponent("AGENTS.md"),
            operation: .createFile,
            previewOriginal: "",
            previewModified: "# Agents\n",
            applyTransform: .writeInstructionMarkdown(content: "# Agents\n")
        )
        let secondAction = HarnessImprovementAction(
            title: "Write inside read-only dir",
            rationale: "second fails",
            category: .goalAlignment,
            targetRelativePath: "locked/CLAUDE.md",
            targetURL: lockedFile,
            operation: .updateFile,
            previewOriginal: "# Locked\n",
            previewModified: "# Locked updated\n",
            applyTransform: .writeInstructionMarkdown(content: "# Locked updated\n")
        )
        let midFailPlan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "guard-proj",
            projectURL: projDir,
            goalProfile: profile,
            actions: [firstAction, secondAction]
        )
        XCTAssertThrowsError(try improver.applyPlan(midFailPlan, selectedActionIds: Set([firstAction.id, secondAction.id]))) { error in
            guard case let HarnessImprovementError.applyFailedAndRolledBack(_, rolledBackCount) = error else {
                return XCTFail("Expected applyFailedAndRolledBack, got \(error)")
            }
            XCTAssertEqual(rolledBackCount, 1)
        }
        XCTAssertFalse(fm.fileExists(atPath: projDir.appendingPathComponent("AGENTS.md").path), "Auto-rollback should remove AGENTS.md after mid-batch failure")
    }

    func testValidateAndApplyAllowsRemovingInProjectBrokenSymlinkPointingOutsideRoot() throws {
        let (root, home, _, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("broken-sym-proj", isDirectory: true)
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)

        let brokenLink = projDir.appendingPathComponent("broken-outside.md")
        try fm.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "../outside/nonexistent.md")
        XCTAssertFalse(PathUtilities.isWithinDirectory(brokenLink, root: projDir))

        let improver = HarnessImprovementService(homeDirectory: home)
        let profile = ProjectGoalProfile(projectPath: projDir.path, summary: "Broken symlink cleanup")
        let removeAction = HarnessImprovementAction(
            title: "Remove broken symlink",
            rationale: "Clean up dangling outside symlink",
            category: .integrity,
            targetRelativePath: "broken-outside.md",
            targetURL: brokenLink,
            operation: .removeBrokenSymlink,
            previewOriginal: "Broken symlink -> ../outside/nonexistent.md",
            previewModified: "",
            applyTransform: .removeBrokenSymlink
        )
        let plan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "broken-sym-proj",
            projectURL: projDir,
            goalProfile: profile,
            actions: [removeAction]
        )

        XCTAssertTrue(improver.validatePlan(plan, selectedActionIds: [removeAction.id]).isEmpty)
        let applyResult = try improver.applyPlan(plan, selectedActionIds: [removeAction.id])
        XCTAssertEqual(applyResult.appliedRelativePaths, ["broken-outside.md"])
        XCTAssertFalse(PathUtilities.entryExists(at: brokenLink))

        let restored = try improver.rollback(applyResult.batch)
        XCTAssertEqual(restored, 1)
        XCTAssertTrue(PathUtilities.inspectSymlink(at: brokenLink).isBroken)
    }

    func testSingleLineJSONWithTwoNonPrefixSecretsDoesNotBreakUpdateJSONSettings() throws {
        let (root, home, _, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("proj-singleline", isDirectory: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let settingsURL = projDir.appendingPathComponent(".claude/settings.json")
        try #"{"apiKey":"custom-secret-alpha-12345","token":"custom-secret-beta-67890","model":"sonnet"}"#
            .write(to: settingsURL, atomically: true, encoding: .utf8)

        let improver = HarnessImprovementService(homeDirectory: home)
        let profile = ProjectGoalProfile(projectPath: projDir.path, summary: "Test")
        let action = HarnessImprovementAction(
            title: "Update Model",
            rationale: "test",
            category: .goalAlignment,
            targetRelativePath: ".claude/settings.json",
            targetURL: settingsURL,
            operation: .updateFile,
            previewOriginal: "",
            previewModified: "",
            applyTransform: .updateJSONSettings(updates: ["model": .string("claude-opus-5")])
        )
        let plan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "proj-singleline",
            projectURL: projDir,
            goalProfile: profile,
            actions: [action]
        )

        let errors = improver.validatePlan(plan, selectedActionIds: [action.id])
        XCTAssertTrue(errors.isEmpty, "validatePlan falsely rejected updateJSONSettings: \(errors)")
    }

    func testJSONCNestedCredentialsPreviewDoesNotLeakValues() throws {
        let (root, home, _, userScan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("proj-jsonc-creds", isDirectory: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let settingsURL = projDir.appendingPathComponent(".claude/settings.json")
        try """
        {
          // JSONC in strict settings.json
          "credentials": {
            "user": "alice-secret-user",
            "pass": "hunter2-secret-pass"
          },
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let project = ProjectScopeScanner(homeDirectory: home).scanSingleProject(at: projDir, userScan: userScan)
        let assessor = HarnessAssessmentService(homeDirectory: home)
        let profile = HarnessGoalInferenceService().inferGoalProfile(for: project)
        let assessment = assessor.assess(project: project, userScan: userScan, goalProfile: profile)
        let improver = HarnessImprovementService(homeDirectory: home)
        let plan = improver.generatePlan(project: project, assessment: assessment, goalProfile: profile, userScan: userScan)

        let settingsAction = try XCTUnwrap(plan.actions.first { $0.targetRelativePath == ".claude/settings.json" })
        XCTAssertFalse(settingsAction.previewOriginal.contains("alice-secret-user"), "previewOriginal leaked nested credential user")
        XCTAssertFalse(settingsAction.previewOriginal.contains("hunter2-secret-pass"), "previewOriginal leaked nested credential pass")
        XCTAssertFalse(settingsAction.diff.unifiedText.contains("alice-secret-user"), "diff leaked nested credential user")
    }

    func testSecretInJSONArrayAndTOMLInlineTableAreRemediated() throws {
        let (root, home, _, userScan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("proj-array-inline", isDirectory: true)
        try fm.createDirectory(at: projDir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let rawArrayToken = "sk-proj-arraySecretValue123456"
        try """
        {
          "mcpServers": {
            "srv": {
              "command": "/usr/bin/true",
              "args": ["--api-key", "\(rawArrayToken)"]
            }
          }
        }
        """.write(to: projDir.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)

        let rawInlineTOMLToken = "sk-codex-inlineTableSecret12345"
        try """
        [mcp_servers.docs]
        command = "/usr/bin/true"
        env = { DOCS_API_KEY = "\(rawInlineTOMLToken)" }
        """.write(to: projDir.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)

        let project = ProjectScopeScanner(homeDirectory: home).scanSingleProject(at: projDir, userScan: userScan)
        let assessor = HarnessAssessmentService(homeDirectory: home)
        let profile = HarnessGoalInferenceService().inferGoalProfile(for: project)
        let assessment = assessor.assess(project: project, userScan: userScan, goalProfile: profile)
        let improver = HarnessImprovementService(homeDirectory: home)
        let plan = improver.generatePlan(project: project, assessment: assessment, goalProfile: profile, userScan: userScan)

        let mcpAction = plan.actions.first { $0.targetRelativePath == ".mcp.json" }
        XCTAssertNotNil(mcpAction, "Secret inside JSON array args[] did not produce remediation action")

        let tomlAction = try XCTUnwrap(plan.actions.first { $0.targetRelativePath == ".codex/config.toml" })
        XCTAssertTrue(tomlAction.validationResult.isValid, "TOML inline table secret remediation produced invalid result: \(tomlAction.validationResult.message ?? "")")
    }

    func testRollbackBackupPermissionsAre0700AndBlobPathTraversalIsBlocked() throws {
        let (root, home, _, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("proj-perms", isDirectory: true)
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        let agentsURL = projDir.appendingPathComponent("AGENTS.md")
        try "# Original\n".write(to: agentsURL, atomically: true, encoding: .utf8)

        let improver = HarnessImprovementService(homeDirectory: home)
        let action = HarnessImprovementAction(
            title: "Update AGENTS.md",
            rationale: "test",
            category: .instructions,
            targetRelativePath: "AGENTS.md",
            targetURL: agentsURL,
            operation: .updateFile,
            previewOriginal: "# Original\n",
            previewModified: "# Updated\n",
            applyTransform: .writeInstructionMarkdown(content: "# Updated\n")
        )
        let plan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "proj-perms",
            projectURL: projDir,
            goalProfile: ProjectGoalProfile(projectPath: projDir.path, summary: "Test"),
            actions: [action]
        )

        let result = try improver.applyPlan(plan, selectedActionIds: [action.id])
        let batchDir = URL(fileURLWithPath: result.batch.batchDirectoryPath, isDirectory: true)
        let blobsDir = batchDir.appendingPathComponent("blobs", isDirectory: true)
        for dir in [improver.rollbackRootDirectory, batchDir, blobsDir] {
            let attrs = try fm.attributesOfItem(atPath: dir.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            XCTAssertEqual(perms, 0o700, "Expected 0o700 permissions on \(dir.lastPathComponent)")
        }

        // Tamper backupBlobName with traversal path and verify rollback refuses it
        let outsideFile = root.appendingPathComponent("outside.txt")
        try "malicious".write(to: outsideFile, atomically: true, encoding: .utf8)
        let tamperedEntry = HarnessRollbackEntry(
            relativePath: "AGENTS.md",
            targetPath: agentsURL.path,
            existed: true,
            wasSymlink: false,
            symlinkTarget: nil,
            backupBlobName: "../../../outside.txt"
        )
        let tamperedBatch = HarnessRollbackBatch(
            id: result.batch.id,
            projectPath: result.batch.projectPath,
            projectName: result.batch.projectName,
            createdAt: result.batch.createdAt,
            batchDirectoryPath: result.batch.batchDirectoryPath,
            entries: [tamperedEntry]
        )
        XCTAssertThrowsError(try improver.rollback(tamperedBatch))
    }

    func testValidatePlanAllowsExistingRedactedTextButBlocksNewRedacted() throws {
        let (root, home, _, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let projDir = root.appendingPathComponent("proj-redacted-doc", isDirectory: true)
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        let claudeURL = projDir.appendingPathComponent("CLAUDE.md")
        let existingDoc = """
        # Security Rules
        Always replace leaked tokens with <REDACTED> in logs.
        """
        try existingDoc.write(to: claudeURL, atomically: true, encoding: .utf8)

        let improver = HarnessImprovementService(homeDirectory: home)
        let profile = ProjectGoalProfile(projectPath: projDir.path, summary: "Docs")

        let safeUpdate = HarnessImprovementAction(
            title: "Append verification section",
            rationale: "Keep existing <REDACTED> documentation",
            category: .goalAlignment,
            targetRelativePath: "CLAUDE.md",
            targetURL: claudeURL,
            operation: .updateFile,
            previewOriginal: existingDoc,
            previewModified: existingDoc + "\nVerify with `swift test`.\n",
            applyTransform: .writeInstructionMarkdown(content: existingDoc + "\nVerify with `swift test`.\n")
        )
        let validPlan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "proj-redacted-doc",
            projectURL: projDir,
            goalProfile: profile,
            actions: [safeUpdate]
        )
        XCTAssertTrue(improver.validatePlan(validPlan, selectedActionIds: [safeUpdate.id]).isEmpty)

        let unsafeUpdate = HarnessImprovementAction(
            title: "Introduce new placeholder",
            rationale: "Should be blocked",
            category: .goalAlignment,
            targetRelativePath: "CLAUDE.md",
            targetURL: claudeURL,
            operation: .updateFile,
            previewOriginal: existingDoc,
            previewModified: existingDoc + "\nAPI_KEY=<REDACTED>\n",
            applyTransform: .writeInstructionMarkdown(content: existingDoc + "\nAPI_KEY=<REDACTED>\n")
        )
        let invalidPlan = HarnessImprovementPlan(
            projectPath: projDir.path,
            projectName: "proj-redacted-doc",
            projectURL: projDir,
            goalProfile: profile,
            actions: [unsafeUpdate]
        )
        let errors = improver.validatePlan(invalidPlan, selectedActionIds: [unsafeUpdate.id])
        XCTAssertTrue(errors.contains { $0.contains("<REDACTED>") })
    }
}
