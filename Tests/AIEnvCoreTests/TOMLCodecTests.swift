import XCTest
@testable import AIEnvCore

final class TOMLCodecTests: XCTestCase {
    func testParseCodexStyleTOML() throws {
        let toml = """
        # Codex global configuration
        model = "gpt-5.4"
        model_reasoning_effort = "high"
        approval_policy = "on-request"
        notify = ["osascript", "-e", "display notification"]

        [features]
        multi_agent = true
        js_repl = false

        [projects."/Users/developer/Projects/ai-env"]
        trust_level = "trusted"

        [mcp_servers.github-mcp-server]
        command = "npx"
        args = ["-y", "@modelcontextprotocol/server-github"]
        env = { GITHUB_PERSONAL_ACCESS_TOKEN = "ghp_1234567890abcdef" }

        [mcp_servers.remote_server]
        url = "https://example.com/mcp"
        enabled = true
        """

        let value = try TOMLCodec.parse(toml)
        XCTAssertEqual(value.value(atKeyPath: "model")?.stringValue, "gpt-5.4")
        XCTAssertEqual(value.value(atKeyPath: "features.multi_agent")?.boolValue, true)
        XCTAssertEqual(value.value(atKeyPath: "features.js_repl")?.boolValue, false)

        let projects = value.value(atKeyPath: "projects")?.objectValue
        XCTAssertEqual(projects?["/Users/developer/Projects/ai-env"]?.value(atKeyPath: "trust_level")?.stringValue, "trusted")

        let gh = value.value(atKeyPath: "mcp_servers.github-mcp-server")
        XCTAssertEqual(gh?.value(atKeyPath: "command")?.stringValue, "npx")
        XCTAssertEqual(gh?.value(atKeyPath: "args")?.arrayValue?.count, 2)
        XCTAssertEqual(
            gh?.value(atKeyPath: "env.GITHUB_PERSONAL_ACCESS_TOKEN")?.stringValue,
            "ghp_1234567890abcdef"
        )
    }

    func testInvalidTOMLReportsLineNumber() {
        let bad = """
        model = "gpt-5"
        broken_line = [1, 2
        """
        let result = TOMLCodec.validate(bad)
        XCTAssertFalse(result.isValid)
        XCTAssertNotNil(result.line)
    }

    func testSurgicalTOMLSectionEditorPreservesCommentsAndUnrelatedTables() throws {
        let original = """
        # Top comment stays intact
        model = "gpt-5.4"

        [projects."/tmp/demo"]
        trust_level = "trusted"

        [mcp_servers.existing]
        command = "node"
        args = ["server.js"]
        """

        let updated = try TOMLSectionEditor.upsertTableSection(
            in: original,
            tablePath: ["mcp_servers", "context7"],
            values: [
                "command": .string("npx"),
                "args": .array([.string("-y"), .string("@upstash/context7-mcp")]),
                "env": .object(["API_KEY": .string("secret-val")])
            ]
        )

        XCTAssertTrue(updated.contains("# Top comment stays intact"))
        let parsed = try TOMLCodec.parse(updated)
        XCTAssertEqual(parsed.value(atKeyPath: "mcp_servers.existing.command")?.stringValue, "node")
        XCTAssertEqual(parsed.value(atKeyPath: "mcp_servers.context7.command")?.stringValue, "npx")
        XCTAssertEqual(parsed.value(atKeyPath: "mcp_servers.context7.env.API_KEY")?.stringValue, "secret-val")

        let removed = try TOMLSectionEditor.removeTableSection(
            in: updated,
            tablePath: ["mcp_servers", "context7"]
        )
        let reparsed = try TOMLCodec.parse(removed)
        XCTAssertNil(reparsed.value(atKeyPath: "mcp_servers.context7"))
        XCTAssertEqual(reparsed.value(atKeyPath: "mcp_servers.existing.command")?.stringValue, "node")
    }
}
