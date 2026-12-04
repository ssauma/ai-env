import XCTest
@testable import AIEnvCore

final class ConfigCodecTests: XCTestCase {
    func testJSONCodecRoundTripAndValidation() throws {
        let input = """
        {
          "model": "claude-opus-5",
          "autoUpdates": true,
          "permissions": { "defaultMode": "plan" },
          "count": 3
        }
        """
        XCTAssertTrue(JSONCodec.validate(input).isValid)
        let parsed = try JSONCodec.parse(input)
        XCTAssertEqual(parsed.value(atKeyPath: "model")?.stringValue, "claude-opus-5")
        XCTAssertEqual(parsed.value(atKeyPath: "autoUpdates")?.boolValue, true)
        XCTAssertEqual(parsed.value(atKeyPath: "permissions.defaultMode")?.stringValue, "plan")
        XCTAssertEqual(parsed.value(atKeyPath: "count")?.intValue, 3)

        let encoded = try JSONCodec.encode(parsed)
        let reparsed = try JSONCodec.parse(encoded)
        XCTAssertEqual(reparsed, parsed)

        XCTAssertFalse(JSONCodec.validate("{ broken json ").isValid)
    }

    func testPlistBinaryAndXMLRoundTrip() throws {
        let value = ConfigValue.object([
            "KeyboardShortcuts_toggleLauncher": .string("Option+Space"),
            "SUAutomaticallyUpdate": .bool(true),
            "launchCount": .int(12),
            "nested": .object(["enabled": .bool(false)])
        ])

        let binaryData = try PlistCodec.encodeBinary(value)
        let parsedBinary = try PlistCodec.parse(binaryData)
        XCTAssertEqual(parsedBinary, value)

        let xmlString = try PlistCodec.toEditableXMLString(binaryData)
        XCTAssertTrue(PlistCodec.validate(xmlString).isValid)
        let parsedXML = try PlistCodec.parse(xmlString)
        XCTAssertEqual(parsedXML, value)
        XCTAssertFalse(PlistCodec.validate("<plist><broken></plist>").isValid)
    }

    func testLineDiffEngine() {
        let old = "a\nb\nc\n"
        let new = "a\nb2\nc\nd\n"
        let diff = LineDiffEngine.diff(original: old, modified: new)
        XCTAssertTrue(diff.hasChanges)
        XCTAssertEqual(diff.removedCount, 1)
        XCTAssertEqual(diff.addedCount, 2)
    }
}
