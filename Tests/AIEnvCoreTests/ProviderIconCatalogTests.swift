import XCTest
@testable import AIEnvCore

final class ProviderIconCatalogTests: XCTestCase {
    func testAllBundledRulesetToolsResolveToValidPNGIconsInLightAndDark() throws {
        let rm = RulesetManager(
            storageDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("aienv-icon-test-\(UUID().uuidString)", isDirectory: true)
        )
        let ruleset = try rm.loadBundledRuleset()
        XCTAssertGreaterThanOrEqual(ruleset.tools.count, 22)

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        for tool in ruleset.tools {
            for appearance in ProviderIconAppearance.allCases {
                let url = ProviderIconCatalog.iconURL(
                    forToolId: tool.id,
                    provider: tool.provider,
                    appearance: appearance
                )
                let resolvedURL = try XCTUnwrap(
                    url,
                    "Missing bundled provider icon for tool '\(tool.id)' (\(tool.provider)) in \(appearance.rawValue) mode"
                )
                XCTAssertTrue(
                    FileManager.default.fileExists(atPath: resolvedURL.path),
                    "Resolved icon file does not exist at \(resolvedURL.path)"
                )
                let data = try Data(contentsOf: resolvedURL)
                XCTAssertGreaterThan(data.count, 100, "Icon file \(resolvedURL.lastPathComponent) is unexpectedly small")
                XCTAssertEqual(
                    data.prefix(8),
                    pngHeader,
                    "Icon file \(resolvedURL.lastPathComponent) does not have a valid PNG header"
                )
            }
        }
    }

    func testAllCLIAssessorKindsAndProviderFallbacksResolve() throws {
        for kind in CLIAssessorKind.allCases {
            for appearance in ProviderIconAppearance.allCases {
                let url = ProviderIconCatalog.iconURL(
                    forToolId: kind.rawValue,
                    provider: kind.provider,
                    appearance: appearance
                )
                XCTAssertNotNil(url, "Missing icon for CLIAssessorKind.\(kind.rawValue) (\(appearance.rawValue))")
            }
        }

        let providers = [
            "Anthropic", "OpenAI", "Google", "Cognition", "Anysphere",
            "Codeium", "GitHub", "AWS", "Roo", "Cline", "Aider",
            "SST", "Sourcegraph", "Continue", "Zed Industries",
            "Microsoft", "Element Labs", "Ollama", "Cross-Provider"
        ]
        for provider in providers {
            for appearance in ProviderIconAppearance.allCases {
                let url = ProviderIconCatalog.iconURL(
                    forToolId: "custom-tool-id",
                    provider: provider,
                    appearance: appearance
                )
                XCTAssertNotNil(url, "Missing provider fallback icon for '\(provider)' (\(appearance.rawValue))")
            }
        }

        XCTAssertNil(ProviderIconCatalog.iconURL(forToolId: "unknown-tool", provider: "Unknown Corp", appearance: .light))
        XCTAssertTrue(ProviderIconCatalog.usesRoundedSquareCrop(forResourceName: "provider-aider"))
        XCTAssertTrue(ProviderIconCatalog.usesRoundedSquareCrop(forResourceName: "provider-zed-ai"))
        XCTAssertFalse(ProviderIconCatalog.usesRoundedSquareCrop(forResourceName: "provider-claude-code"))
    }
}
