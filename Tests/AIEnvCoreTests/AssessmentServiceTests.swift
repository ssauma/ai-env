import XCTest
@testable import AIEnvCore

final class AssessmentServiceTests: XCTestCase {
    private func makeSandbox() throws -> (home: URL, rulesetDir: URL, assessDir: URL, scan: ScanResult) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-assess-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        let assessDir = root.appendingPathComponent("assessments", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        // Claude Code + CLAUDE.md + rules/style.md
        try fm.createDirectory(at: home.appendingPathComponent(".claude/rules"), withIntermediateDirectories: true)
        try """
        {
          "model": "claude-opus-5",
          "permissions": { "defaultMode": "plan" }
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        try """
        # Global Rules
        Always write tests first.
        ## Git Workflow
        Never push directly to main.
        """.write(to: home.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        try """
        # Style Guide
        Token leak test: sk-secret-token-1234567890
        """.write(to: home.appendingPathComponent(".claude/rules/style.md"), atomically: true, encoding: .utf8)

        // Codex + AGENTS.md
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try """
        model = "gpt-5.4"
        approval_policy = "never"
        sandbox_mode = "danger-full-access"
        """.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try """
        # Global Rules
        Prefer clear commit messages.
        ## Git Workflow
        Always branch before committing.
        """.write(to: home.appendingPathComponent(".codex/AGENTS.md"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let scan = scanner.scan(ruleset: effective)
        return (home, rulesetDir, assessDir, scan)
    }

    func testInstructionAnalyzerExtractsTokensOverlapAndRedactsSecrets() throws {
        let (home, _, _, scan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        let inventory = InstructionAnalyzer.analyze(scan: scan, homeDirectory: home)
        XCTAssertEqual(inventory.documents.count, 3)
        XCTAssertGreaterThan(inventory.totalEstimatedTokens, 10)
        XCTAssertTrue(inventory.sharedHeadingOverlap.contains("Global Rules"))
        XCTAssertTrue(inventory.sharedHeadingOverlap.contains("Git Workflow"))

        let styleDoc = try XCTUnwrap(inventory.documents.first { $0.path.hasSuffix("style.md") })
        XCTAssertFalse(styleDoc.redactedContent.contains("sk-secret-token-1234567890"))
        XCTAssertTrue(styleDoc.redactedContent.contains(SecretRedactor.redactedPlaceholder))

        let payload = InstructionAnalyzer.buildAssessmentContextPayload(
            scan: scan,
            inventory: inventory,
            focus: .fullSystem
        )
        XCTAssertFalse(payload.contains("sk-secret-token-1234567890"))
        XCTAssertTrue(payload.contains("CLAUDE.md"))
        XCTAssertTrue(payload.contains("AGENTS.md"))
    }

    func testBuildInvocationUsesReadOnlyFlagsPerCLI() throws {
        let (home, _, assessDir, _) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        let service = CLIAssessmentService(homeDirectory: home, storageDirectory: assessDir)
        let workDir = home

        let claude = DetectedCLIAssessor(kind: .claudeCode, executablePath: "/usr/local/bin/claude", version: "2.1")
        let claudeInv = service.buildInvocation(for: claude, prompt: "hello", workingDirectory: workDir)
        XCTAssertTrue(claudeInv.arguments.contains("-p"))
        XCTAssertTrue(claudeInv.arguments.contains("--no-session-persistence"))
        XCTAssertTrue(claudeInv.arguments.contains("--tools"))
        XCTAssertTrue(claudeInv.arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(claudeInv.arguments.contains("--disable-slash-commands"))
        XCTAssertEqual(claudeInv.standardInput, "hello")

        let codex = DetectedCLIAssessor(kind: .codex, executablePath: "/opt/homebrew/bin/codex", version: "0.170")
        let codexInv = service.buildInvocation(for: codex, prompt: "hello", workingDirectory: workDir)
        XCTAssertTrue(codexInv.arguments.contains("read-only"))
        XCTAssertTrue(codexInv.arguments.contains("--ephemeral"))
        XCTAssertTrue(codexInv.arguments.contains("--skip-git-repo-check"))
        XCTAssertTrue(codexInv.arguments.contains("--ignore-rules"))
        XCTAssertTrue(codexInv.arguments.contains("mcp_servers={}"))
        XCTAssertEqual(codexInv.standardInput, "hello")

        let agy = DetectedCLIAssessor(kind: .antigravity, executablePath: "/Users/developer/.gemini/bin/agy", version: "1.0")
        let agyInv = service.buildInvocation(for: agy, prompt: "hello", workingDirectory: workDir)
        XCTAssertTrue(agyInv.arguments.contains("--print"))
        XCTAssertTrue(agyInv.arguments.contains("plan"))
        XCTAssertTrue(agyInv.arguments.contains("--disable-slash-commands"))

        let gemini = DetectedCLIAssessor(kind: .geminiCLI, executablePath: "/opt/homebrew/bin/gemini", version: "0.1")
        let geminiInv = service.buildInvocation(for: gemini, prompt: "hello", workingDirectory: workDir)
        XCTAssertTrue(geminiInv.arguments.contains("-s"))
        XCTAssertTrue(geminiInv.arguments.contains("-p"))
        XCTAssertEqual(geminiInv.standardInput, "hello")
    }

    func testParseOutputsParallelExecutionAndHistoryPersistence() async throws {
        let (home, rulesetDir, assessDir, scan) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        let mockJSONResponse = """
        Here is your assessment:
        ```json
        {
          "overallScore": 76,
          "summary": "Codex sandbox_mode is danger-full-access and rules overlap across CLAUDE.md and AGENTS.md.",
          "categories": [
            { "name": "Security", "score": 60, "summary": "Codex approval_policy=never" }
          ],
          "findings": [
            {
              "severity": "high",
              "category": "Security",
              "title": "Unrestricted Codex Sandbox",
              "detail": "approval_policy=never with danger-full-access",
              "affectedPaths": ["~/.codex/config.toml"],
              "recommendation": "Use on-request and workspace-write"
            }
          ],
          "instructionOptimizations": [
            {
              "toolId": "codex",
              "itemId": "agents-md",
              "path": "~/.codex/AGENTS.md",
              "rationale": "Consolidated duplicate rules and clarified git workflow",
              "estimatedTokenDelta": -15,
              "optimizedContent": "# Global Rules\\nAlways branch and verify tests before PR.\\n"
            }
          ],
          "actionPlan": [
            { "priority": 1, "title": "Tighten Codex sandbox", "detail": "Set workspace-write" }
          ]
        }
        ```
        """

        let service = CLIAssessmentService(
            homeDirectory: home,
            storageDirectory: assessDir,
            processExecutor: { invocation, _ in
                if invocation.executable.contains("codex") {
                    return CLIProcessOutput(exitCode: 0, stdout: "# Markdown Only Report\nLooks fine.", stderr: "")
                }
                return CLIProcessOutput(exitCode: 0, stdout: mockJSONResponse, stderr: "")
            }
        )

        let assessors = [
            DetectedCLIAssessor(kind: .claudeCode, executablePath: "/usr/bin/claude", version: "2.1"),
            DetectedCLIAssessor(kind: .codex, executablePath: "/usr/bin/codex", version: "0.170")
        ]

        let runs = await service.runParallelAssessments(
            assessors: assessors,
            focus: .fullSystem,
            scan: scan
        )

        XCTAssertEqual(runs.count, 2)
        let claudeRun = try XCTUnwrap(runs.first { $0.assessorId == "claudeCode" })
        XCTAssertEqual(claudeRun.report.overallScore, 76)
        XCTAssertEqual(claudeRun.report.findings.count, 1)
        XCTAssertEqual(claudeRun.report.instructionOptimizations.count, 1)
        XCTAssertEqual(claudeRun.report.instructionOptimizations.first?.estimatedTokenDelta, -15)

        let codexRun = try XCTUnwrap(runs.first { $0.assessorId == "codex" })
        XCTAssertNil(codexRun.report.overallScore)
        XCTAssertTrue(codexRun.report.rawMarkdownFallback?.contains("Markdown Only Report") == true)

        // Verify persisted history
        let saved = service.listRuns()
        XCTAssertEqual(saved.count, 2)
        try service.deleteRun(id: claudeRun.id)
        XCTAssertEqual(service.listRuns().count, 1)

        // Verify MCP tool & CLI instructions subcommand
        let mcpServer = AIEnvMCPServer(
            rulesetManager: RulesetManager(storageDirectory: rulesetDir),
            scanner: ScannerService(homeDirectory: home),
            snapshotService: SnapshotService(homeDirectory: home),
            backupRoot: home.appendingPathComponent(".ai-env/backups")
        )
        let (exitCode, cliOut) = mcpServer.executeCLI(arguments: ["instructions"])
        XCTAssertEqual(exitCode, 0)
        XCTAssertFalse(cliOut.contains("sk-secret-token-1234567890"))
        XCTAssertTrue(cliOut.contains("AGENTS.md"))

        let mcpCall = #"{"jsonrpc":"2.0","id":99,"method":"tools/call","params":{"name":"aienv_instruction_audit","arguments":{}}}"#
        let mcpResp = try JSONCodec.parse(try XCTUnwrap(mcpServer.handleRequestLine(mcpCall)))
        let text = try XCTUnwrap(mcpResp.value(atKeyPath: "result.content")?.arrayValue?.first?.value(atKeyPath: "text")?.stringValue)
        XCTAssertTrue(text.contains("sharedHeadingOverlap"))
    }

    func testCLIProcessOutputCombinedErrorMessagePrioritizesStdoutFailureOverStderrWarning() {
        let authFailureOutput = CLIProcessOutput(
            exitCode: 1,
            stdout: "Failed to authenticate: this login reached its time limit. Run `claude auth login` with token sk-proj-secretValue123456.",
            stderr: "Permission allow rule \"Write(*)\" lets Write run without asking only in the working directories."
        )
        let msg = authFailureOutput.combinedErrorMessage
        XCTAssertTrue(msg.hasPrefix("Failed to authenticate:"))
        XCTAssertTrue(msg.contains("claude auth login"))
        XCTAssertTrue(msg.contains("[stderr] Permission allow rule"))
        XCTAssertFalse(msg.contains("sk-proj-secretValue123456"))

        let stderrOnly = CLIProcessOutput(exitCode: 1, stdout: "", stderr: "fatal: repository error")
        XCTAssertEqual(stderrOnly.combinedErrorMessage, "fatal: repository error")

        let stdoutOnly = CLIProcessOutput(exitCode: 1, stdout: "Login expired", stderr: "")
        XCTAssertEqual(stdoutOnly.combinedErrorMessage, "Login expired")
    }

    func testEnrichedEnvironmentAddsHomebrewAndStripsCLAUDECODE() {
        let fakeHome = URL(fileURLWithPath: "/tmp/fake-home-env", isDirectory: true)
        let env = CLIAssessmentService.enrichedEnvironment(
            forExecutable: "/opt/homebrew/bin/codex",
            base: [
                "PATH": "/usr/bin:/bin",
                "CLAUDECODE": "1",
                "HOME": fakeHome.path
            ],
            homeDirectory: fakeHome
        )

        XCTAssertNil(env["CLAUDECODE"])
        let pathParts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(pathParts.contains("/usr/bin"))
        XCTAssertTrue(pathParts.contains("/opt/homebrew/bin"))
        XCTAssertTrue(pathParts.contains("/usr/local/bin"))
        XCTAssertTrue(pathParts.contains(fakeHome.appendingPathComponent(".local/bin").path))
    }
}
