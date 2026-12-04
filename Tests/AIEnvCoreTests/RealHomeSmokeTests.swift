import XCTest
@testable import AIEnvCore

/// Strictly read-only smoke test verifying AIEnvCore handles real local AI configs cleanly.
final class RealHomeSmokeTests: XCTestCase {
    func testReadOnlyRealHomeScanSucceedsWithoutParseErrorsOnCodex() throws {
        let tempRulesetDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aienv-smoke-ruleset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRulesetDir) }

        let rm = RulesetManager(storageDirectory: tempRulesetDir)
        let effective = try rm.loadEffectiveRuleset()

        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let scanner = ScannerService(homeDirectory: realHome)
        let scan = scanner.scan(ruleset: effective)

        // Should never crash and should detect tools on this machine if present
        XCTAssertEqual(scan.rulesetVersion, effective.activeVersion)

        // If ~/.codex/config.toml exists on this machine, verify TOMLCodec parses it without error
        if let codex = scan.tools.first(where: { $0.id == "codex" }),
           let configToml = codex.item(withId: "config-toml"),
           configToml.exists {
            XCTAssertNil(configToml.parseError, "Real ~/.codex/config.toml parse error: \(configToml.parseError ?? "")")
        }

        // Verify cross-provider matrices build cleanly
        _ = CrossProviderComparator.buildSettingsMatrix(from: scan)
        _ = CrossProviderComparator.buildMCPMatrix(from: scan)
        _ = CrossProviderComparator.buildAssetMatrix(from: scan)
    }
}
