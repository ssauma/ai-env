import XCTest
@testable import AIEnvCore

final class SecretRedactorTests: XCTestCase {
    func testRedactsKeysAndTokenHeuristicsAndPreservesLocalSecrets() {
        let original = ConfigValue.object([
            "model": .string("claude-opus-5"),
            "env": .object([
                "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": .string("1"),
                "OPENAI_API_KEY": .string("sk-proj-1234567890abcdef")
            ]),
            "oauthAccount": .object([
                "emailAddress": .string("user@example.com"),
                "accessToken": .string("tok_12345")
            ]),
            "mcpServers": .object([
                "github": .object([
                    "command": .string("npx"),
                    "env": .object([
                        "GITHUB_PERSONAL_ACCESS_TOKEN": .string("ghp_abcdef1234567890")
                    ])
                ])
            ])
        ])

        let (redacted, paths) = SecretRedactor.redact(original, extraKeyPatterns: ["oauthAccount*"])
        XCTAssertEqual(redacted.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
        XCTAssertEqual(redacted.value(atKeyPath: "env.CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS")?.stringValue, "1")
        XCTAssertEqual(redacted.value(atKeyPath: "env.OPENAI_API_KEY")?.stringValue, SecretRedactor.redactedPlaceholder)
        XCTAssertEqual(redacted.value(atKeyPath: "oauthAccount.emailAddress")?.stringValue, SecretRedactor.redactedPlaceholder)
        XCTAssertEqual(
            redacted.value(atKeyPath: "mcpServers.github.env.GITHUB_PERSONAL_ACCESS_TOKEN")?.stringValue,
            SecretRedactor.redactedPlaceholder
        )
        XCTAssertFalse(paths.isEmpty)

        // Modify non-secret setting and merge preserving existing local secrets
        let incomingEdited = redacted.setting(.string("claude-haiku-5-5"), atKeyPath: "model")
        let merged = SecretRedactor.mergePreservingLocalSecrets(incoming: incomingEdited, existingLocal: original)
        XCTAssertEqual(merged.value(atKeyPath: "model")?.stringValue, "claude-haiku-5-5")
        XCTAssertEqual(merged.value(atKeyPath: "env.OPENAI_API_KEY")?.stringValue, "sk-proj-1234567890abcdef")
        XCTAssertEqual(
            merged.value(atKeyPath: "mcpServers.github.env.GITHUB_PERSONAL_ACCESS_TOKEN")?.stringValue,
            "ghp_abcdef1234567890"
        )
    }
}
