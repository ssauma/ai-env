import XCTest
@testable import AIEnvCore

final class R1HardeningAndConsolidationTests: XCTestCase {
    private func makeTempRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testSafeReadDataRejectsOversizedFiles() throws {
        let root = try makeTempRoot("aienv-saferead")
        defer { try? FileManager.default.removeItem(at: root) }

        let smallURL = root.appendingPathComponent("small.txt")
        try "hello world".write(to: smallURL, atomically: true, encoding: .utf8)
        let smallData = try PathUtilities.safeReadData(at: smallURL, maxBytes: 64)
        XCTAssertEqual(String(data: smallData, encoding: .utf8), "hello world")
        XCTAssertEqual(try PathUtilities.safeReadString(at: smallURL, maxBytes: 64), "hello world")

        let overURL = root.appendingPathComponent("oversized.bin")
        // Create a sparse 256 KB file and test with a 1024-byte cap so it rejects cleanly without allocating large buffers
        FileManager.default.createFile(atPath: overURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: overURL)
        try handle.truncate(atOffset: 262_144)
        try handle.close()

        XCTAssertThrowsError(try PathUtilities.safeReadData(at: overURL, maxBytes: 1024)) { error in
            guard case let PathReadError.fileTooLarge(path, sizeBytes, maxBytes) = error else {
                return XCTFail("Expected PathReadError.fileTooLarge, got \(error)")
            }
            XCTAssertEqual(path, overURL.path)
            XCTAssertEqual(sizeBytes, 262_144)
            XCTAssertEqual(maxBytes, 1024)
        }
    }

    func testPathUtilitiesParseKeyValueLinesAndDirectoryBoundary() throws {
        let parsed = PathUtilities.parseKeyValueLines("""
        # Comment line
        
        export API_HOST="https://example.com"
        MODE='strict'
        PLAIN_KEY = simple_value
        """)
        XCTAssertEqual(parsed["API_HOST"], "https://example.com")
        XCTAssertEqual(parsed["MODE"], "strict")
        XCTAssertEqual(parsed["PLAIN_KEY"], "simple_value")

        let root = try makeTempRoot("aienv-boundary")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("proj", isDirectory: true)
        let siblingDir = root.appendingPathComponent("proj-other", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try "secret".write(to: outsideDir.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)

        // Valid paths (existing root + non-existent child beneath valid ancestor)
        XCTAssertTrue(PathUtilities.isWithinDirectory(projectDir, root: projectDir))
        XCTAssertTrue(PathUtilities.isWithinDirectory(projectDir.appendingPathComponent("nested/new.md"), root: projectDir))

        // Prefix collision (`proj-other` vs `proj/`) and `..` traversal must fail
        XCTAssertFalse(PathUtilities.isWithinDirectory(siblingDir.appendingPathComponent("file.txt"), root: projectDir))
        XCTAssertFalse(PathUtilities.isWithinDirectory(projectDir.appendingPathComponent("../outside/secret.txt"), root: projectDir))

        // Symlink escape (both direct file symlink and non-existent child inside symlinked dir)
        let escapingFileLink = projectDir.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(
            atPath: escapingFileLink.path,
            withDestinationPath: "../outside/secret.txt"
        )
        XCTAssertFalse(PathUtilities.isWithinDirectory(escapingFileLink, root: projectDir))

        let escapingDirLink = projectDir.appendingPathComponent("escape-dir")
        try FileManager.default.createSymbolicLink(
            atPath: escapingDirLink.path,
            withDestinationPath: "../outside"
        )
        XCTAssertFalse(PathUtilities.isWithinDirectory(escapingDirLink.appendingPathComponent("new-file.txt"), root: projectDir))
    }

    func testIsWithinDirectoryRejectsBrokenSymlinkEscapingRoot() throws {
        let root = try makeTempRoot("aienv-broken-boundary")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let brokenEscapingLink = projectDir.appendingPathComponent("broken-escape.md")
        try FileManager.default.createSymbolicLink(
            atPath: brokenEscapingLink.path,
            withDestinationPath: "../outside/nonexistent.md"
        )
        XCTAssertFalse(PathUtilities.isWithinDirectory(brokenEscapingLink, root: projectDir))
    }

    func testJSONCodecFlexibleDecodingAndJSONCValidation() throws {
        let jsoncText = """
        {
          // Line comment with URL https://example.com/a/b
          "editor.tabSize": 2,
          /* Block comment */
          "files.trimTrailingWhitespace": true,
        }
        """

        let strictResult = JSONCodec.validate(jsoncText, allowJSONC: false)
        XCTAssertFalse(strictResult.isValid)

        let jsoncResult = JSONCodec.validate(jsoncText, allowJSONC: true)
        XCTAssertTrue(jsoncResult.isValid)

        let parsed = try JSONCodec.parse(jsoncText, allowJSONC: true)
        XCTAssertEqual(parsed.value(atKeyPath: "editor.tabSize")?.intValue, 2)

        // YAMLValidator checks
        let validYAML = """
        ---
        # Aider / Continue style YAML
        model: claude-opus-5
        auto-commits: true
        prompts:
          - name: review
            description: |
              Multi-line prompt text:
              not: a: key
        flow: [1, 2, {a: true}]
        """
        XCTAssertTrue(YAMLValidator.validate(validYAML).isValid)

        let tabYAML = "model: gpt-5\n\tbad_indent: true\n"
        let tabValidation = YAMLValidator.validate(tabYAML)
        XCTAssertFalse(tabValidation.isValid)
        XCTAssertEqual(tabValidation.line, 2)

        let unclosedBracketYAML = "items: [one, two\n"
        XCTAssertFalse(YAMLValidator.validate(unclosedBracketYAML).isValid)

        let unterminatedQuoteYAML = "name: \"unterminated\n"
        XCTAssertFalse(YAMLValidator.validate(unterminatedQuoteYAML).isValid)

        // Flexible JSON extraction & decoding
        struct SamplePayload: Decodable, Equatable {
            let status: String
            let score: Int
        }
        let fencedOutput = """
        Here is the analysis:
        ```json
        {"status": "ok", "score": 92}
        ```
        Done.
        """
        let extracted = JSONCodec.extractFirstJSONObject(from: fencedOutput)
        XCTAssertEqual(extracted, #"{"status": "ok", "score": 92}"#)
        XCTAssertEqual(JSONCodec.decodeFlexible(fencedOutput, as: SamplePayload.self), SamplePayload(status: "ok", score: 92))
        XCTAssertEqual(
            JSONCodec.decodeFlexible(#"Prefix {"status":"ok","score":88} suffix"#, as: SamplePayload.self),
            SamplePayload(status: "ok", score: 88)
        )
    }

    func testConfigEditorEditsJSONCAndPreservesSymlinkWithUniqueBackups() throws {
        let root = try makeTempRoot("aienv-editor-r1")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("proj", isDirectory: true)
        let vscodeDir = projectDir.appendingPathComponent(".vscode", isDirectory: true)
        let backupDir = root.appendingPathComponent("edit-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: vscodeDir, withIntermediateDirectories: true)

        let settingsURL = vscodeDir.appendingPathComponent("settings.json")
        try """
        {
          // IDE comment
          "editor.fontSize": 14,
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let projectItem = ProjectConfigItem(
            projectPath: projectDir.path,
            relativePath: ".vscode/settings.json",
            resolvedURL: settingsURL,
            toolId: "vscode-mcp",
            toolName: "VS Code",
            kind: .settings,
            format: .json,
            allowJSONC: true,
            size: 50,
            modifiedAt: nil,
            symlinkInfo: .notSymlink,
            parseError: nil,
            parsedValue: nil
        )
        let scannedJSONC = projectItem.toScannedItem()
        XCTAssertTrue(scannedJSONC.rule.allowJSONC)

        let editor = ConfigEditorService(defaultEditBackupDirectory: backupDir)
        let doc = try editor.loadEditableContent(for: scannedJSONC)
        XCTAssertEqual(doc.parsedValue?.value(atKeyPath: "editor.fontSize")?.intValue, 14)

        let updatedJSONC = """
        {
          // Updated IDE comment
          "editor.fontSize": 16,
        }
        """
        XCTAssertTrue(editor.validate(text: updatedJSONC, for: scannedJSONC).isValid)
        try editor.save(text: updatedJSONC, to: scannedJSONC, editBackupDir: backupDir)
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), updatedJSONC)

        // Symlink preservation + sub-millisecond non-colliding backups
        let agentsDir = root.appendingPathComponent("home/.agents", isDirectory: true)
        let claudeDir = root.appendingPathComponent("home/.claude", isDirectory: true)
        try FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let canonicalURL = agentsDir.appendingPathComponent("INSTRUCTIONS.md")
        try "# Shared v1\n".write(to: canonicalURL, atomically: true, encoding: .utf8)
        let symlinkURL = claudeDir.appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(
            atPath: symlinkURL.path,
            withDestinationPath: "../.agents/INSTRUCTIONS.md"
        )

        let rule = ConfigItemRule(
            id: "claude-md",
            label: "CLAUDE.md",
            path: symlinkURL.path,
            kind: .rules,
            format: .markdown
        )
        let symItem = ScannedItem(
            toolId: "claude-code",
            rule: rule,
            resolvedURL: symlinkURL,
            exists: true,
            isDirectory: false,
            size: 12,
            modifiedAt: nil,
            symlinkInfo: PathUtilities.inspectSymlink(at: symlinkURL),
            parsedValue: nil,
            parseError: nil,
            children: []
        )

        try editor.save(text: "# Shared v2\n", to: symItem, editBackupDir: backupDir)
        try editor.save(text: "# Shared v3\n", to: symItem, editBackupDir: backupDir)

        let afterSym = PathUtilities.inspectSymlink(at: symlinkURL)
        XCTAssertTrue(afterSym.isSymlink, "ConfigEditorService.save must preserve symlink instead of replacing with regular file")
        XCTAssertEqual(afterSym.target, "../.agents/INSTRUCTIONS.md")
        XCTAssertEqual(try String(contentsOf: canonicalURL, encoding: .utf8), "# Shared v3\n")

        let backups = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        // 1 backup from settings.json + 2 distinct backups from rapid consecutive CLAUDE.md saves
        XCTAssertEqual(backups.count, 3)
    }

    func testSecretRedactorCoversAllTokenAndKeyValueFormats() {
        let tokens = [
            "sk-proj-abc1234567890xyz",
            "sk_live_51HabcDEF987654321",
            "ghp_1234567890abcdefABCDEF12",
            "AIzaSyD-1234567890abcdefghij",
            "xoxb-1234567890-abcdef",
            "AKIAIOSFODNN7EXAMPLE",
            "npm_1234567890abcdef",
            "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        ]

        let markdownInput = """
        # Notes
        OpenAI: \(tokens[0])
        Stripe: \(tokens[1])
        GitHub: \(tokens[2])
        Google: \(tokens[3])
        Slack: \(tokens[4])
        AWS: \(tokens[5])
        npm: \(tokens[6])
        JWT: \(tokens[7])
        Authorization: Bearer super_secret_bearer_token_12345
        Safe placeholder: ${OPENAI_API_KEY}
        """

        let redactedMarkdown = SecretRedactor.redactInlineSecrets(markdownInput)
        for token in tokens {
            XCTAssertFalse(redactedMarkdown.contains(token), "Token leaked in markdown redaction: \(token)")
        }
        XCTAssertFalse(redactedMarkdown.contains("super_secret_bearer_token_12345"))
        XCTAssertTrue(redactedMarkdown.contains("${OPENAI_API_KEY}"))
        XCTAssertTrue(redactedMarkdown.contains(SecretRedactor.redactedPlaceholder))

        let yamlAndBrokenConfigs = """
        api_key: literal-yaml-secret-9988
        password: "yaml-password-value"
        API_KEY=env-inline-secret-value
        {"token": "broken-json-token-value", "unclosed": [
        auth_secret = "broken-toml-secret-value"
        """
        let redactedText = SecretRedactor.redactInlineSecrets(yamlAndBrokenConfigs)
        XCTAssertFalse(redactedText.contains("literal-yaml-secret-9988"))
        XCTAssertFalse(redactedText.contains("yaml-password-value"))
        XCTAssertFalse(redactedText.contains("env-inline-secret-value"))
        XCTAssertFalse(redactedText.contains("broken-json-token-value"))
        XCTAssertFalse(redactedText.contains("broken-toml-secret-value"))

        let mdFindings = SecretRedactor.detectSecretFindings(in: markdownInput, path: "CLAUDE.md", format: .markdown)
        XCTAssertGreaterThanOrEqual(mdFindings.count, 8)
        for finding in mdFindings {
            XCTAssertTrue(finding.maskedPreview.contains(SecretRedactor.redactedPlaceholder))
            for token in tokens {
                XCTAssertFalse(finding.maskedPreview.contains(token))
            }
        }

        let yamlFindings = SecretRedactor.detectSecretFindings(in: yamlAndBrokenConfigs, path: ".aider.conf.yml", format: .yaml)
        XCTAssertGreaterThanOrEqual(yamlFindings.count, 4)
    }

    func testSnapshotRedactsMarkdownYAMLJSONCSkipsOversizedAndCleansPartialDir() throws {
        let root = try makeTempRoot("aienv-snap-r1")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let backupRoot = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/Code/User"), withIntermediateDirectories: true)

        // Markdown with inline secret
        let claudeMD = home.appendingPathComponent(".claude/CLAUDE.md")
        try "# Rules\nUse key sk-markdown-secret-12345678\n".write(to: claudeMD, atomically: true, encoding: .utf8)

        // YAML inside rules dir or skills
        let skillDir = home.appendingPathComponent(".claude/skills/helper", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try "name: helper\napi_key: yaml-skill-secret-value\n".write(
            to: skillDir.appendingPathComponent("config.yaml"),
            atomically: true,
            encoding: .utf8
        )

        // Oversized > 10MB file inside skills dir (sparse file)
        let bigFile = skillDir.appendingPathComponent("huge-model-dump.txt")
        FileManager.default.createFile(atPath: bigFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: bigFile)
        try handle.truncate(atOffset: 11_000_000)
        try handle.close()

        // JSONC settings in VS Code (IDE)
        let vscodeSettings = home.appendingPathComponent(".config/Code/User/settings.json")
        try """
        {
          // Local VS Code config
          "editor.fontSize": 13,
          "custom.apiKey": "vscode-secret-token-value",
        }
        """.write(to: vscodeSettings, atomically: true, encoding: .utf8)

        // Custom effective ruleset with Claude Code + VS Code User settings
        let ruleset = EffectiveRuleset(
            tools: [
                ToolRule(
                    id: "claude-code",
                    name: "Claude Code",
                    provider: "Anthropic",
                    category: .cliAgent,
                    detectPaths: ["~/.claude"],
                    items: [
                        ConfigItemRule(id: "claude-md", label: "CLAUDE.md", path: "~/.claude/CLAUDE.md", kind: .rules, format: .markdown),
                        ConfigItemRule(id: "skills", label: "Skills", path: "~/.claude/skills", kind: .skills, format: .directory)
                    ]
                ),
                ToolRule(
                    id: "vscode-mcp",
                    name: "VS Code",
                    provider: "Microsoft",
                    category: .ide,
                    detectPaths: ["~/.config/Code/User"],
                    items: [
                        ConfigItemRule(id: "settings", label: "Settings", path: "~/.config/Code/User/settings.json", kind: .settings, format: .json, allowJSONC: true)
                    ]
                )
            ],
            activeVersion: "1.0.0",
            bundledVersion: "1.0.0",
            sourceDescription: "test",
            overrideCount: 0,
            isPinned: false,
            updatedAt: "2026-12-14"
        )

        let scanner = ScannerService(homeDirectory: home)
        let scan = scanner.scan(ruleset: ruleset)
        let snapService = SnapshotService(homeDirectory: home)

        let record = try snapService.createSnapshot(
            label: "redacted-r1",
            secretMode: .redacted,
            scanResult: scan,
            backupRoot: backupRoot
        )

        // Oversized file skipped with warning, snapshot still succeeds
        XCTAssertTrue(record.manifest.warnings.contains(where: { $0.contains("huge-model-dump.txt") }))
        XCTAssertFalse(record.manifest.entries.contains(where: { $0.originalPath.contains("huge-model-dump.txt") }))

        // Markdown & YAML redacted in payload
        let payloadMD = try String(
            contentsOf: record.directoryURL.appendingPathComponent("payload/home/.claude/CLAUDE.md"),
            encoding: .utf8
        )
        XCTAssertFalse(payloadMD.contains("sk-markdown-secret-12345678"))
        XCTAssertTrue(payloadMD.contains(SecretRedactor.redactedPlaceholder))

        let payloadYAML = try String(
            contentsOf: record.directoryURL.appendingPathComponent("payload/home/.claude/skills/helper/config.yaml"),
            encoding: .utf8
        )
        XCTAssertFalse(payloadYAML.contains("yaml-skill-secret-value"))
        XCTAssertTrue(payloadYAML.contains(SecretRedactor.redactedPlaceholder))

        // JSONC redacted in payload
        let payloadVSCode = try JSONCodec.parse(
            Data(contentsOf: record.directoryURL.appendingPathComponent("payload/home/.config/Code/User/settings.json")),
            allowJSONC: true
        )
        XCTAssertEqual(payloadVSCode.value(atKeyPath: "custom.apiKey")?.stringValue, SecretRedactor.redactedPlaceholder)

        // Update local JSONC non-secret field while keeping local JSONC secret, then restore with preserveLocalSecrets: true
        try """
        {
          // Local edit
          "editor.fontSize": 18,
          "custom.apiKey": "vscode-secret-token-value",
        }
        """.write(to: vscodeSettings, atomically: true, encoding: .utf8)

        let vscodeEntry = try XCTUnwrap(record.manifest.entries.first { $0.originalPath.hasSuffix("Code/User/settings.json") })
        _ = try snapService.restoreSnapshot(
            record,
            selectedEntryIds: [vscodeEntry.id],
            preserveLocalSecrets: true,
            backupRoot: backupRoot,
            currentScan: scanner.scan(ruleset: ruleset)
        )

        let restoredVSCode = try JSONCodec.parse(Data(contentsOf: vscodeSettings), allowJSONC: true)
        XCTAssertEqual(restoredVSCode.value(atKeyPath: "editor.fontSize")?.intValue, 13)
        XCTAssertEqual(restoredVSCode.value(atKeyPath: "custom.apiKey")?.stringValue, "vscode-secret-token-value")

        // Failing manifestWriter must clean up partial snapshot directory
        struct SimulatedWriteError: Error {}
        let failingBackupRoot = root.appendingPathComponent("failing-backups", isDirectory: true)
        let failingSnap = SnapshotService(homeDirectory: home) { _, _ in
            throw SimulatedWriteError()
        }
        XCTAssertThrowsError(try failingSnap.createSnapshot(
            label: "should-clean",
            secretMode: .full,
            scanResult: scan,
            backupRoot: failingBackupRoot
        ))
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: failingBackupRoot.path)) ?? []
        XCTAssertTrue(leftover.isEmpty, "Failed createSnapshot must clean up partial snapshotDir")
    }

    func testLiveProcessExecutorHandlesEarlyExitAndCancellation() async throws {
        let workDir = FileManager.default.temporaryDirectory
        // 1. Early-exiting child with large stdin must NOT throw NSFileHandleOperationException
        let largeInput = String(repeating: "line-of-input-data\n", count: 8_000)
        let earlyExitInvocation = CLIInvocation(
            executable: "/usr/bin/true",
            arguments: [],
            standardInput: largeInput,
            workingDirectory: workDir
        )
        let earlyResult = try await CLIAssessmentService.liveProcessExecutor(earlyExitInvocation, 5.0)
        XCTAssertEqual(earlyResult.exitCode, 0)

        // 2. Task cancellation terminates child and throws CancellationError promptly
        let sleepInvocation = CLIInvocation(
            executable: "/bin/sleep",
            arguments: ["10"],
            standardInput: nil,
            workingDirectory: workDir
        )
        let cancelTask = Task {
            try await CLIAssessmentService.liveProcessExecutor(sleepInvocation, 10.0)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        // 3. Timeout terminates child and throws CLIAssessmentError.timedOut
        do {
            _ = try await CLIAssessmentService.liveProcessExecutor(sleepInvocation, 0.15)
            XCTFail("Expected CLIAssessmentError.timedOut")
        } catch let err as CLIAssessmentError {
            if case .timedOut = err {
                // Expected
            } else {
                XCTFail("Expected .timedOut, got \(err)")
            }
        }
    }

    func testAssetCentralizationHashHandlesCyclicSymlinks() throws {
        let root = try makeTempRoot("aienv-cycle-hash")
        defer { try? FileManager.default.removeItem(at: root) }

        let skillDir = root.appendingPathComponent("cyclic-skill", isDirectory: true)
        let subDir = skillDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "# Skill\n".write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        // Create cyclic symlink back to parent skill directory
        try FileManager.default.createSymbolicLink(
            atPath: subDir.appendingPathComponent("loop").path,
            withDestinationPath: ".."
        )

        let service = AssetCentralizationService(homeDirectory: root)
        let hash1 = service.computeDeterministicHash(at: skillDir)
        let hash2 = service.computeDeterministicHash(at: skillDir)
        XCTAssertFalse(hash1.isEmpty)
        XCTAssertEqual(hash1, hash2)
    }

    func testAuditRecordExistsAndCoversAllR1Items() throws {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let repoRoot = testsDir.deletingLastPathComponent().deletingLastPathComponent()
        let auditURL = repoRoot.appendingPathComponent("docs/AUDIT_RECORD.md")

        XCTAssertTrue(FileManager.default.fileExists(atPath: auditURL.path))
        let content = try PathUtilities.safeReadString(at: auditURL)
        for index in 1...18 {
            let id = String(format: "AUD-%02d", index)
            XCTAssertTrue(content.contains(id), "docs/AUDIT_RECORD.md missing \(id)")
        }
        XCTAssertTrue(content.contains("SecretRedactor.redactInlineSecrets"))
        XCTAssertTrue(content.contains("JSONCodec.extractFirstJSONObject"))
        XCTAssertTrue(content.contains("PathUtilities.safeReadData"))
        XCTAssertTrue(content.contains("ProjectRegistryService"))
    }

    func testBundledIDERulesEnableJSONCAndConfigEditorSavesScannedItem() throws {
        let root = try makeTempRoot("aienv-bundled-jsonc")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        let backupDir = root.appendingPathComponent("edit-backups", isDirectory: true)
        let vscodeUserDir = home.appendingPathComponent("Library/Application Support/Code/User", isDirectory: true)
        try FileManager.default.createDirectory(at: vscodeUserDir, withIntermediateDirectories: true)

        let effective = try RulesetManager(storageDirectory: rulesetDir).loadEffectiveRuleset()
        let vscodeRule = try XCTUnwrap(effective.tools.first { $0.id == "vscode-mcp" })
        let vscodeSettingsRule = try XCTUnwrap(vscodeRule.items.first { $0.id == "user-settings" })
        XCTAssertTrue(vscodeSettingsRule.allowJSONC)

        let cursorRule = try XCTUnwrap(effective.tools.first { $0.id == "cursor" })
        let cursorSettingsRule = try XCTUnwrap(cursorRule.items.first { $0.id == "user-settings" })
        let cursorMCPRule = try XCTUnwrap(cursorRule.items.first { $0.id == "mcp-json" })
        XCTAssertTrue(cursorSettingsRule.allowJSONC)
        XCTAssertTrue(cursorMCPRule.allowJSONC)

        let settingsURL = vscodeUserDir.appendingPathComponent("settings.json")
        try """
        {
          // Bundled VS Code JSONC
          "editor.tabSize": 2,
        }
        """.write(to: settingsURL, atomically: true, encoding: .utf8)

        let scan = ScannerService(homeDirectory: home).scan(ruleset: effective)
        let scannedVSCode = try XCTUnwrap(scan.tools.first { $0.id == "vscode-mcp" }?.item(withId: "user-settings"))
        XCTAssertTrue(scannedVSCode.rule.allowJSONC)
        XCTAssertNil(scannedVSCode.parseError)

        let editor = ConfigEditorService(defaultEditBackupDirectory: backupDir)
        let doc = try editor.loadEditableContent(for: scannedVSCode)
        XCTAssertEqual(doc.parsedValue?.value(atKeyPath: "editor.tabSize")?.intValue, 2)

        let updated = """
        {
          // Edited VS Code JSONC
          "editor.tabSize": 4,
        }
        """
        XCTAssertTrue(editor.validate(text: updated, for: scannedVSCode).isValid)
        try editor.save(text: updated, to: scannedVSCode, editBackupDir: backupDir)
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), updated)
    }

    func testDiagnosticRepairAnalyzeParseErrorScrubsPreviewSecretsWhileKeepingDiskContent() throws {
        let root = try makeTempRoot("aienv-diag-redact")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)

        let rawSecret = "sk-proj-diagSecretToken987654321"
        try """
        {
          // Strict JSON violation (comment + trailing comma)
          "env": {
            "OPENAI_API_KEY": "\(rawSecret)",
          },
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        let effective = try RulesetManager(storageDirectory: rulesetDir).loadEffectiveRuleset()
        let scan = ScannerService(homeDirectory: home).scan(ruleset: effective)
        let parseIssue = try XCTUnwrap(scan.diagnostics.first { $0.kind == .parseError && $0.toolId == "claude-code" })

        let analysis = DiagnosticRepairService(homeDirectory: home).analyze(issue: parseIssue, scan: scan)
        let fix = try XCTUnwrap(analysis.proposedFixes.first)
        let previewOrig = try XCTUnwrap(fix.previewOriginal)
        let previewMod = try XCTUnwrap(fix.previewModified)

        XCTAssertFalse(previewOrig.contains(rawSecret))
        XCTAssertFalse(previewMod.contains(rawSecret))
        XCTAssertTrue(previewOrig.contains(SecretRedactor.redactedPlaceholder))
        XCTAssertTrue(previewMod.contains(SecretRedactor.redactedPlaceholder))

        guard case let .replaceFileContent(_, _, _, newContent) = fix.action else {
            return XCTFail("Expected .replaceFileContent action, got \(fix.action)")
        }
        XCTAssertTrue(newContent.contains(rawSecret))
        XCTAssertFalse(newContent.contains(SecretRedactor.redactedPlaceholder))
        XCTAssertTrue(JSONCodec.validate(newContent, allowJSONC: false).isValid)
    }

    func testJSONCWithCRLFLineEndings() throws {
        let jsoncCRLF = "{\r\n  // Line comment\r\n  \"editor.tabSize\": 2,\r\n  \"valid\": true,\r\n}\r\n"
        let validation = JSONCodec.validate(jsoncCRLF, allowJSONC: true)
        XCTAssertTrue(validation.isValid, "JSONC with CRLF failed validation: \(validation.message ?? "")")
        let parsed = try JSONCodec.parse(jsoncCRLF, allowJSONC: true)
        XCTAssertEqual(parsed.value(atKeyPath: "editor.tabSize")?.intValue, 2)
        XCTAssertEqual(parsed.value(atKeyPath: "valid")?.boolValue, true)
    }

    func testQuotedTOMLNonSecretKeyNotFlaggedOrRedacted() {
        let toml = """
        "model" = "gpt-5.4"
        'reasoning_effort' = 'high'
        """
        let redacted = SecretRedactor.redactInlineSecrets(toml)
        XCTAssertTrue(redacted.contains("gpt-5.4"), "Non-secret quoted TOML key was falsely redacted: \(redacted)")
        XCTAssertTrue(redacted.contains("high"), "Non-secret single-quoted TOML key was falsely redacted: \(redacted)")

        let findings = SecretRedactor.detectSecretFindings(in: toml, path: ".codex/config.toml", format: .toml)
        XCTAssertTrue(findings.isEmpty, "Non-secret quoted TOML keys triggered false secret findings: \(findings)")
    }

    func testBearerTokenDetectedInMarkdown() {
        let md = "Use `Bearer super_secret_bearer_token_998877` in the Authorization header.\n"
        let redacted = SecretRedactor.redactInlineSecrets(md)
        XCTAssertFalse(redacted.contains("super_secret_bearer_token_998877"))

        let findings = SecretRedactor.detectSecretFindings(in: md, path: "CLAUDE.md", format: .markdown)
        XCTAssertFalse(findings.isEmpty, "Bearer token in markdown was missed by detectSecretFindings")
    }
}
