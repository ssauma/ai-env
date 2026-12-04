import XCTest
@testable import AIEnvCore

final class SnapshotServiceTests: XCTestCase {
    private func makeSandbox() throws -> (home: URL, backupRoot: URL, rulesetManager: RulesetManager) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("aienv-snap-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let backupRoot = root.appendingPathComponent("backups", isDirectory: true)
        let rulesetDir = root.appendingPathComponent("rulesets", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        // Shared skill & symlink in Claude
        let sharedSkill = home.appendingPathComponent(".agents/skills/my-skill", isDirectory: true)
        try fm.createDirectory(at: sharedSkill, withIntermediateDirectories: true)
        try "skill body".write(to: sharedSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let claudeSkills = home.appendingPathComponent(".claude/skills", isDirectory: true)
        try fm.createDirectory(at: claudeSkills, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: claudeSkills.appendingPathComponent("my-skill").path,
            withDestinationPath: "../../.agents/skills/my-skill"
        )

        // Claude settings with secret key
        try """
        {
          "model": "claude-opus-5",
          "env": {
            "OPENAI_API_KEY": "sk-secret-value-12345"
          }
        }
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)

        // Codex config + auth.json
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try "model = \"gpt-5.4\"\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        try "{\"token\": \"super-secret-auth\"}".write(to: codexDir.appendingPathComponent("auth.json"), atomically: true, encoding: .utf8)

        let rm = RulesetManager(storageDirectory: rulesetDir)
        return (home, backupRoot, rm)
    }

    func testFullSnapshotVerifyTamperAndRestoreWithPreRestoreBackup() throws {
        let (home, backupRoot, rm) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let snapshotService = SnapshotService(homeDirectory: home)

        let scan1 = scanner.scan(ruleset: effective)
        let record = try snapshotService.createSnapshot(
            label: "initial-full",
            secretMode: .full,
            scanResult: scan1,
            backupRoot: backupRoot
        )

        XCTAssertTrue(snapshotService.verifySnapshot(record).isValid)

        // Symlink preserved verbatim in manifest
        let symEntry = record.manifest.entries.first { $0.originalPath == "~/.claude/skills/my-skill" }
        XCTAssertEqual(symEntry?.entryKind, .symlink)
        XCTAssertEqual(symEntry?.symlinkTarget, "../../.agents/skills/my-skill")

        // Modify local file and delete symlink
        let settingsURL = home.appendingPathComponent(".claude/settings.json")
        try "{\"model\": \"changed-model\"}\n".write(to: settingsURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: home.appendingPathComponent(".claude/skills/my-skill"))

        let diffs = snapshotService.diffSnapshot(record)
        let settingsDiff = diffs.first { $0.entry.originalPath == "~/.claude/settings.json" }
        XCTAssertEqual(settingsDiff?.status, .modified)
        let symDiff = diffs.first { $0.entry.originalPath == "~/.claude/skills/my-skill" }
        XCTAssertEqual(symDiff?.status, .missingLocally)

        // Selective restore
        let scan2 = scanner.scan(ruleset: effective)
        let idsToRestore = Set([settingsDiff!.id, symDiff!.id])
        let report = try snapshotService.restoreSnapshot(
            record,
            selectedEntryIds: idsToRestore,
            preserveLocalSecrets: true,
            backupRoot: backupRoot,
            currentScan: scan2
        )

        XCTAssertEqual(report.restoredCount, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(report.safetySnapshotLabel.hasPrefix("pre-restore-"))

        // Verify restored file & symlink & safety snapshot existence
        let restoredSettings = try JSONCodec.parse(Data(contentsOf: settingsURL))
        XCTAssertEqual(restoredSettings.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
        let restoredSym = PathUtilities.inspectSymlink(at: home.appendingPathComponent(".claude/skills/my-skill"))
        XCTAssertTrue(restoredSym.isSymlink)
        XCTAssertEqual(restoredSym.target, "../../.agents/skills/my-skill")

        let allSnaps = snapshotService.listSnapshots(in: backupRoot)
        XCTAssertEqual(allSnaps.count, 2) // initial-full + pre-restore-*

        // Tamper payload file & check verification catches it
        let payloadSettings = record.directoryURL
            .appendingPathComponent("payload/home/.claude/settings.json")
        try Data("tampered".utf8).write(to: payloadSettings)
        let tamperedVer = snapshotService.verifySnapshot(record)
        XCTAssertFalse(tamperedVer.isValid)
        XCTAssertEqual(tamperedVer.mismatchedChecksums.count, 1)
    }

    func testRedactedSnapshotExcludesAuthAndPreservesLocalSecretOnRestore() throws {
        let (home, backupRoot, rm) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }

        let effective = try rm.loadEffectiveRuleset()
        let scanner = ScannerService(homeDirectory: home)
        let snapshotService = SnapshotService(homeDirectory: home)

        let scan1 = scanner.scan(ruleset: effective)
        let redactedRecord = try snapshotService.createSnapshot(
            label: "shareable",
            secretMode: .redacted,
            scanResult: scan1,
            backupRoot: backupRoot
        )

        // auth.json must not appear in redacted snapshot
        XCTAssertFalse(redactedRecord.manifest.entries.contains { $0.originalPath.hasSuffix("auth.json") })

        // Payload settings.json must have <REDACTED>
        let payloadSettings = redactedRecord.directoryURL.appendingPathComponent("payload/home/.claude/settings.json")
        let payloadParsed = try JSONCodec.parse(Data(contentsOf: payloadSettings))
        XCTAssertEqual(
            payloadParsed.value(atKeyPath: "env.OPENAI_API_KEY")?.stringValue,
            SecretRedactor.redactedPlaceholder
        )

        // Mutate local non-secret model, keep local secret intact
        let localSettingsURL = home.appendingPathComponent(".claude/settings.json")
        try """
        {
          "model": "other-model",
          "env": {
            "OPENAI_API_KEY": "sk-secret-value-12345"
          }
        }
        """.write(to: localSettingsURL, atomically: true, encoding: .utf8)

        let settingsEntry = redactedRecord.manifest.entries.first { $0.originalPath == "~/.claude/settings.json" }!
        _ = try snapshotService.restoreSnapshot(
            redactedRecord,
            selectedEntryIds: [settingsEntry.id],
            preserveLocalSecrets: true,
            backupRoot: backupRoot,
            currentScan: scanner.scan(ruleset: effective)
        )

        let afterRestore = try JSONCodec.parse(Data(contentsOf: localSettingsURL))
        XCTAssertEqual(afterRestore.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
        // Secret was preserved instead of overwritten by <REDACTED>!
        XCTAssertEqual(afterRestore.value(atKeyPath: "env.OPENAI_API_KEY")?.stringValue, "sk-secret-value-12345")
    }
}
