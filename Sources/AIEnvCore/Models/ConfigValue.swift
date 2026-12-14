import Foundation

/// Validation result for structured configuration text.
public struct SyntaxValidationResult: Sendable, Equatable {
    public let isValid: Bool
    public let message: String?
    public let line: Int?

    public init(isValid: Bool, message: String? = nil, line: Int? = nil) {
        self.isValid = isValid
        self.message = message
        self.line = line
    }

    public static let valid = SyntaxValidationResult(isValid: true)
}

/// Strictly typed, Sendable representation of JSON, TOML, and Property List values.
public enum ConfigValue: Sendable, Equatable, Hashable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    case null
    case array([ConfigValue])
    case object([String: ConfigValue])

    public var objectValue: [String: ConfigValue]? {
        if case let .object(dict) = self { return dict }
        return nil
    }

    public var arrayValue: [ConfigValue]? {
        if case let .array(arr) = self { return arr }
        return nil
    }

    public var stringValue: String? {
        if case let .string(str) = self { return str }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(val) = self { return val }
        return nil
    }

    public var intValue: Int64? {
        if case let .int(val) = self { return val }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case let .double(val): return val
        case let .int(val): return Double(val)
        default: return nil
        }
    }

    public var displayString: String {
        switch self {
        case let .string(s):
            return s
        case let .int(i):
            return String(i)
        case let .double(d):
            return String(d)
        case let .bool(b):
            return b ? "true" : "false"
        case let .date(date):
            return ISO8601DateFormatter().string(from: date)
        case let .data(data):
            return "<Data: \(data.count) bytes>"
        case .null:
            return "null"
        case let .array(items):
            return "[\(items.count) items]"
        case let .object(dict):
            return "{\(dict.count) keys}"
        }
    }

    /// Reads a value at a dot-separated key path, falling back to an exact key match when keys themselves contain dots.
    public func value(atKeyPath keyPath: String) -> ConfigValue? {
        let trimmed = keyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        if case let .object(dict) = self, let exact = dict[trimmed] {
            return exact
        }
        let segments = trimmed.split(separator: ".").map(String.init)
        return value(atPathSegments: segments)
    }

    public func value(atPathSegments segments: [String]) -> ConfigValue? {
        var current: ConfigValue = self
        for (index, segment) in segments.enumerated() {
            guard case let .object(dict) = current else { return nil }
            if let direct = dict[segment] {
                current = direct
            } else {
                // Support keys with dots in remaining suffix
                let remaining = segments[index...].joined(separator: ".")
                if let exactRemaining = dict[remaining] {
                    return exactRemaining
                }
                return nil
            }
        }
        return current
    }

    public func setting(_ newValue: ConfigValue, atKeyPath keyPath: String) -> ConfigValue {
        let segments = keyPath.split(separator: ".").map(String.init)
        return setting(newValue, atPathSegments: segments)
    }

    public func setting(_ newValue: ConfigValue, atPathSegments segments: [String]) -> ConfigValue {
        guard let head = segments.first else {
            return newValue
        }
        var dict = self.objectValue ?? [:]
        if segments.count == 1 {
            dict[head] = newValue
        } else {
            let child = dict[head] ?? .object([:])
            dict[head] = child.setting(newValue, atPathSegments: Array(segments.dropFirst()))
        }
        return .object(dict)
    }

    public func removing(atKeyPath keyPath: String) -> ConfigValue {
        if case var .object(dict) = self, dict[keyPath] != nil {
            dict.removeValue(forKey: keyPath)
            return .object(dict)
        }
        let segments = keyPath.split(separator: ".").map(String.init)
        return removing(atPathSegments: segments)
    }

    public func removing(atPathSegments segments: [String]) -> ConfigValue {
        guard let head = segments.first, case var .object(dict) = self else {
            return self
        }
        if segments.count == 1 {
            dict.removeValue(forKey: head)
        } else if let existing = dict[head] {
            dict[head] = existing.removing(atPathSegments: Array(segments.dropFirst()))
        }
        return .object(dict)
    }

    /// Flattens nested objects into sorted `(path, value)` pairs for structured inspection.
    public func flattenedKeyValues(prefix: String = "") -> [(path: String, value: ConfigValue)] {
        switch self {
        case let .object(dict):
            var result: [(String, ConfigValue)] = []
            for key in dict.keys.sorted() {
                let nextPrefix = prefix.isEmpty ? key : "\(prefix).\(key)"
                if let child = dict[key] {
                    if case let .object(sub) = child, !sub.isEmpty {
                        result.append(contentsOf: child.flattenedKeyValues(prefix: nextPrefix))
                    } else {
                        result.append((nextPrefix, child))
                    }
                }
            }
            return result
        default:
            return prefix.isEmpty ? [] : [(prefix, self)]
        }
    }

    // MARK: - Foundation Bridging

    public static func fromFoundation(_ raw: Any) -> ConfigValue {
        if raw is NSNull {
            return .null
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let date = raw as? Date {
            return .date(date)
        }
        if let data = raw as? Data {
            return .data(data)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let objCType = String(cString: number.objCType)
            if objCType == "f" || objCType == "d" {
                return .double(number.doubleValue)
            }
            return .int(number.int64Value)
        }
        if let arr = raw as? [Any] {
            return .array(arr.map(fromFoundation))
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: ConfigValue] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                mapped[k] = fromFoundation(v)
            }
            return .object(mapped)
        }
        return .string(String(describing: raw))
    }

    public func toFoundation(jsonCompatible: Bool = false) -> Any {
        switch self {
        case let .string(s):
            return s
        case let .int(i):
            return NSNumber(value: i)
        case let .double(d):
            return NSNumber(value: d)
        case let .bool(b):
            return NSNumber(value: b)
        case let .date(date):
            return jsonCompatible ? ISO8601DateFormatter().string(from: date) : date
        case let .data(data):
            return jsonCompatible ? data.base64EncodedString() : data
        case .null:
            return NSNull()
        case let .array(items):
            return items.map { $0.toFoundation(jsonCompatible: jsonCompatible) }
        case let .object(dict):
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                if jsonCompatible, case .null = v {
                    out[k] = NSNull()
                } else {
                    out[k] = v.toFoundation(jsonCompatible: jsonCompatible)
                }
            }
            return out
        }
    }
}

/// Errors produced by JSON or Plist serialization/parsing.
public enum ConfigCodecError: Error, LocalizedError, Sendable {
    case invalidUTF8
    case invalidRootContainer(String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "File content is not valid UTF-8 text."
        case let .invalidRootContainer(expected):
            return "Expected root container of type \(expected)."
        case let .parseFailed(message):
            return message
        }
    }
}

/// JSON parser, encoder, and validator.
public enum JSONCodec {
    public static func parse(_ data: Data, allowJSONC: Bool = false) throws -> ConfigValue {
        if allowJSONC, let text = String(data: data, encoding: .utf8) {
            return try parse(text, allowJSONC: true)
        }
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return ConfigValue.fromFoundation(obj)
    }

    public static func parse(_ text: String, allowJSONC: Bool = false) throws -> ConfigValue {
        let source = allowJSONC ? stripJSONC(text) : text
        guard let data = source.data(using: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return ConfigValue.fromFoundation(obj)
    }

    /// Strips `//` line comments, `/* */` block comments, and trailing commas outside string literals.
    public static func stripJSONC(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let chars = Array(normalized)
        var stripped: [Character] = []
        stripped.reserveCapacity(chars.count)

        var i = 0
        var inString = false
        var escaped = false

        while i < chars.count {
            let ch = chars[i]
            if inString {
                stripped.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if ch == "\"" {
                inString = true
                stripped.append(ch)
                i += 1
                continue
            }

            if ch == "/" && i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "/" {
                    i += 2
                    while i < chars.count && chars[i] != "\n" && chars[i] != "\r" {
                        i += 1
                    }
                    continue
                } else if next == "*" {
                    i += 2
                    while i < chars.count {
                        if chars[i] == "*" && i + 1 < chars.count && chars[i + 1] == "/" {
                            i += 2
                            break
                        }
                        if chars[i] == "\n" {
                            stripped.append("\n")
                        }
                        i += 1
                    }
                    continue
                }
            }

            stripped.append(ch)
            i += 1
        }

        // Second pass: remove trailing commas before '}' or ']' outside strings
        var out: [Character] = []
        out.reserveCapacity(stripped.count)
        inString = false
        escaped = false
        i = 0

        while i < stripped.count {
            let ch = stripped[i]
            if inString {
                out.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }

            if ch == "," {
                var j = i + 1
                while j < stripped.count && (stripped[j] == " " || stripped[j] == "\t" || stripped[j] == "\n" || stripped[j] == "\r") {
                    j += 1
                }
                if j < stripped.count && (stripped[j] == "}" || stripped[j] == "]") {
                    i += 1
                    continue
                }
            }

            out.append(ch)
            i += 1
        }

        return String(out)
    }

    public static func encode(_ value: ConfigValue, prettyPrinted: Bool = true) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
        if prettyPrinted {
            options.insert(.prettyPrinted)
        }
        return try JSONSerialization.data(
            withJSONObject: value.toFoundation(jsonCompatible: true),
            options: options
        )
    }

    public static func encodeString(_ value: ConfigValue, prettyPrinted: Bool = true) throws -> String {
        let data = try encode(value, prettyPrinted: prettyPrinted)
        guard let str = String(data: data, encoding: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        return str + "\n"
    }

    public static func validate(_ text: String, allowJSONC: Bool = false) -> SyntaxValidationResult {
        let source = allowJSONC ? stripJSONC(text) : text
        guard let data = source.data(using: .utf8) else {
            return SyntaxValidationResult(isValid: false, message: "Invalid UTF-8 encoding")
        }
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            return .valid
        } catch let nsError as NSError {
            let line = extractLineNumber(from: nsError.localizedDescription)
            return SyntaxValidationResult(isValid: false, message: nsError.localizedDescription, line: line)
        }
    }

    /// Extracts the first balanced JSON object `{ ... }` from raw or markdown-fenced text.
    public static func extractFirstJSONObject(from text: String) -> String? {
        if let fenced = extractFencedJSON(from: text) {
            if let balancedInFence = scanBalancedJSONObject(in: fenced) {
                return balancedInFence
            }
        }
        return scanBalancedJSONObject(in: text)
    }

    /// Decodes `type` from direct JSON, fenced ```json blocks, or the first balanced `{ ... }` object.
    public static func decodeFlexible<T: Decodable>(_ rawOutput: String, as type: T.Type) -> T? {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoder = JSONDecoder()

        if let data = trimmed.data(using: .utf8),
           let direct = try? decoder.decode(T.self, from: data) {
            return direct
        }

        if let fenced = extractFencedJSON(from: trimmed),
           let data = fenced.data(using: .utf8),
           let parsed = try? decoder.decode(T.self, from: data) {
            return parsed
        }

        if let extracted = extractFirstJSONObject(from: trimmed),
           let data = extracted.data(using: .utf8),
           let parsed = try? decoder.decode(T.self, from: data) {
            return parsed
        }

        return nil
    }

    private static func extractFencedJSON(from text: String) -> String? {
        let pattern = #"```(?:json|jsonc)?\s*\n([\s\S]*?)\n```"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let innerRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func scanBalancedJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func extractLineNumber(from message: String) -> Int? {
        let pattern = #"line\s+(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        if let match = regex.firstMatch(in: message, options: [], range: range),
           let numRange = Range(match.range(at: 1), in: message) {
            return Int(message[numRange])
        }
        return nil
    }
}

/// Property List (.plist) parser, XML/binary encoder, and validator.
public enum PlistCodec {
    public static func parse(_ data: Data) throws -> ConfigValue {
        var format: PropertyListSerialization.PropertyListFormat = .xml
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        return ConfigValue.fromFoundation(obj)
    }

    public static func parse(_ text: String) throws -> ConfigValue {
        guard let data = text.data(using: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        return try parse(data)
    }

    public static func encodeXML(_ value: ConfigValue) throws -> Data {
        let sanitized = stripNullsForPlist(value)
        return try PropertyListSerialization.data(
            fromPropertyList: sanitized.toFoundation(jsonCompatible: false),
            format: .xml,
            options: 0
        )
    }

    public static func encodeBinary(_ value: ConfigValue) throws -> Data {
        let sanitized = stripNullsForPlist(value)
        return try PropertyListSerialization.data(
            fromPropertyList: sanitized.toFoundation(jsonCompatible: false),
            format: .binary,
            options: 0
        )
    }

    public static func toEditableXMLString(_ data: Data) throws -> String {
        let value = try parse(data)
        let xmlData = try encodeXML(value)
        guard let text = String(data: xmlData, encoding: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        return text
    }

    public static func validate(_ text: String) -> SyntaxValidationResult {
        guard let data = text.data(using: .utf8) else {
            return SyntaxValidationResult(isValid: false, message: "Invalid UTF-8 encoding")
        }
        do {
            var format: PropertyListSerialization.PropertyListFormat = .xml
            _ = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
            return .valid
        } catch let nsError as NSError {
            let line = (nsError.userInfo["NSDebugDescription"] as? String).flatMap { extractLineNumber(from: $0) }
                ?? extractLineNumber(from: nsError.localizedDescription)
            return SyntaxValidationResult(isValid: false, message: nsError.localizedDescription, line: line)
        }
    }

    private static func stripNullsForPlist(_ value: ConfigValue) -> ConfigValue {
        switch value {
        case .null:
            return .string("")
        case let .array(items):
            return .array(items.compactMap { item in
                if case .null = item { return nil }
                return stripNullsForPlist(item)
            })
        case let .object(dict):
            var cleaned: [String: ConfigValue] = [:]
            for (k, v) in dict {
                if case .null = v { continue }
                cleaned[k] = stripNullsForPlist(v)
            }
            return .object(cleaned)
        default:
            return value
        }
    }

    private static func extractLineNumber(from message: String) -> Int? {
        let pattern = #"line\s+(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        if let match = regex.firstMatch(in: message, options: [], range: range),
           let numRange = Range(match.range(at: 1), in: message) {
            return Int(message[numRange])
        }
        return nil
    }
}

/// Deterministic lightweight YAML syntax validator for project and tool YAML configs (e.g. `.aider.conf.yml`, `.continue/config.yaml`).
public enum YAMLValidator {
    public static func validate(_ text: String) -> SyntaxValidationResult {
        guard text.data(using: .utf8) != nil else {
            return SyntaxValidationResult(isValid: false, message: "Invalid UTF-8 encoding")
        }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var inSingleQuote = false
        var inDoubleQuote = false
        var quoteStartLine: Int?
        var flowStack: [(char: Character, line: Int)] = []
        var blockScalarBaseIndent: Int?
        var blockScalarContentIndent: Int?
        var lastStructuralIndent: Int = -1

        for (index, rawLine) in lines.enumerated() {
            let lineNum = index + 1

            // Check leading tabs outside multiline quoted strings or block scalars
            if !inSingleQuote && !inDoubleQuote {
                var leadingTabs = false
                var indentCount = 0
                for ch in rawLine {
                    if ch == " " {
                        indentCount += 1
                    } else if ch == "\t" {
                        leadingTabs = true
                        break
                    } else {
                        break
                    }
                }

                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

                if let baseIndent = blockScalarBaseIndent {
                    if trimmed.isEmpty {
                        continue
                    }
                    if indentCount > baseIndent {
                        if let contentIndent = blockScalarContentIndent {
                            if indentCount >= contentIndent {
                                continue
                            }
                        } else {
                            blockScalarContentIndent = indentCount
                            continue
                        }
                    }
                    // Exited block scalar
                    blockScalarBaseIndent = nil
                    blockScalarContentIndent = nil
                }

                if leadingTabs {
                    return SyntaxValidationResult(
                        isValid: false,
                        message: "Tabs are not allowed for YAML indentation.",
                        line: lineNum
                    )
                }

                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    continue
                }

                // Document start/end markers at top level
                if flowStack.isEmpty && (trimmed == "---" || trimmed == "..." || trimmed.hasPrefix("--- ") || trimmed.hasPrefix("... ")) {
                    lastStructuralIndent = -1
                    continue
                }

                let prevFlowDepth = flowStack.count
                // Scan characters on this line for quotes, comments, and flow brackets
                let scanResult = scanLineState(
                    rawLine,
                    lineNum: lineNum,
                    inSingleQuote: &inSingleQuote,
                    inDoubleQuote: &inDoubleQuote,
                    quoteStartLine: &quoteStartLine,
                    flowStack: &flowStack
                )
                if !scanResult.isValid {
                    return scanResult
                }

                // If inside an open quote or flow collection (before or after), skip key-value structure check
                if inSingleQuote || inDoubleQuote || prevFlowDepth > 0 || !flowStack.isEmpty {
                    continue
                }

                // Strip trailing comment outside quotes to inspect structural content
                let codePart = stripTrailingComment(from: trimmed)
                if codePart.isEmpty {
                    continue
                }

                // Check for block scalar indicator at end of value (`|`, `>`, `|-`, `|+`, `>-`, `>+`, `|2`, etc.)
                if isBlockScalarStart(codePart) {
                    blockScalarBaseIndent = indentCount
                    blockScalarContentIndent = nil
                }

                // Validate structural line form (list item, mapping key: value, or indented plain scalar continuation)
                let isListItem = codePart == "-" || codePart.hasPrefix("- ")
                let hasMappingColon = containsYAMLMappingColon(codePart)
                let isFlowLiteral = (codePart.hasPrefix("[") && codePart.hasSuffix("]"))
                    || (codePart.hasPrefix("{") && codePart.hasSuffix("}"))

                if isListItem || hasMappingColon || isFlowLiteral {
                    lastStructuralIndent = indentCount
                } else if lastStructuralIndent >= 0 && indentCount > lastStructuralIndent {
                    // Multiline plain scalar continuation indented deeper than its key/list entry
                    continue
                } else {
                    return SyntaxValidationResult(
                        isValid: false,
                        message: "Invalid YAML syntax: expected 'key: value' mapping or '-' sequence item.",
                        line: lineNum
                    )
                }
            } else {
                // Continuing a multiline quoted string
                let scanResult = scanLineState(
                    rawLine,
                    lineNum: lineNum,
                    inSingleQuote: &inSingleQuote,
                    inDoubleQuote: &inDoubleQuote,
                    quoteStartLine: &quoteStartLine,
                    flowStack: &flowStack
                )
                if !scanResult.isValid {
                    return scanResult
                }
            }
        }

        if inSingleQuote || inDoubleQuote {
            return SyntaxValidationResult(
                isValid: false,
                message: "Unterminated quoted string in YAML.",
                line: quoteStartLine
            )
        }

        if let unclosed = flowStack.last {
            return SyntaxValidationResult(
                isValid: false,
                message: "Unclosed '\(unclosed.char)' in YAML flow collection.",
                line: unclosed.line
            )
        }

        return .valid
    }

    private static func scanLineState(
        _ line: String,
        lineNum: Int,
        inSingleQuote: inout Bool,
        inDoubleQuote: inout Bool,
        quoteStartLine: inout Int?,
        flowStack: inout [(char: Character, line: Int)]
    ) -> SyntaxValidationResult {
        let chars = Array(line)
        var i = 0
        var escaped = false

        while i < chars.count {
            let ch = chars[i]
            if inDoubleQuote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                    quoteStartLine = nil
                }
                i += 1
                continue
            }
            if inSingleQuote {
                if ch == "'" {
                    if i + 1 < chars.count && chars[i + 1] == "'" {
                        i += 2
                        continue
                    }
                    inSingleQuote = false
                    quoteStartLine = nil
                }
                i += 1
                continue
            }

            // Comment starts when `#` is at start of line or preceded by whitespace
            if ch == "#" && (i == 0 || chars[i - 1] == " " || chars[i - 1] == "\t") {
                break
            }

            if ch == "\"" {
                inDoubleQuote = true
                quoteStartLine = lineNum
            } else if ch == "'" {
                inSingleQuote = true
                quoteStartLine = lineNum
            } else if ch == "[" || ch == "{" {
                flowStack.append((ch, lineNum))
            } else if ch == "]" {
                guard let last = flowStack.last, last.char == "[" else {
                    return SyntaxValidationResult(
                        isValid: false,
                        message: "Unexpected ']' without matching '['.",
                        line: lineNum
                    )
                }
                flowStack.removeLast()
            } else if ch == "}" {
                guard let last = flowStack.last, last.char == "{" else {
                    return SyntaxValidationResult(
                        isValid: false,
                        message: "Unexpected '}' without matching '{'.",
                        line: lineNum
                    )
                }
                flowStack.removeLast()
            }

            i += 1
        }
        return .valid
    }

    private static func stripTrailingComment(from line: String) -> String {
        let chars = Array(line)
        var inSingle = false
        var inDouble = false
        var escaped = false

        for i in chars.indices {
            let ch = chars[i]
            if inDouble {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
            } else if inSingle {
                if ch == "'" {
                    inSingle = false
                }
            } else {
                if ch == "#" && (i == 0 || chars[i - 1] == " " || chars[i - 1] == "\t") {
                    return String(chars[..<i]).trimmingCharacters(in: .whitespaces)
                } else if ch == "\"" {
                    inDouble = true
                } else if ch == "'" {
                    inSingle = true
                }
            }
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func isBlockScalarStart(_ codePart: String) -> Bool {
        // Matches `key: |`, `key: >-`, `- |`, `key: |2+`, etc.
        let pattern = #"(?:^-\s*|:\s+)[|>][+-]?\d*[+-]?$"#
        return codePart.range(of: pattern, options: .regularExpression) != nil
    }

    private static func containsYAMLMappingColon(_ codePart: String) -> Bool {
        let chars = Array(codePart)
        var inSingle = false
        var inDouble = false
        var escaped = false

        for i in chars.indices {
            let ch = chars[i]
            if inDouble {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
            } else if inSingle {
                if ch == "'" {
                    inSingle = false
                }
            } else {
                if ch == "\"" {
                    inDouble = true
                } else if ch == "'" {
                    inSingle = true
                } else if ch == ":" {
                    let isLast = (i == chars.count - 1)
                    let nextIsSpace = !isLast && (chars[i + 1] == " " || chars[i + 1] == "\t")
                    if (isLast || nextIsSpace) && i > 0 {
                        return true
                    }
                }
            }
        }
        return false
    }
}
