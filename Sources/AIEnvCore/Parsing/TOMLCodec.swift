import Foundation

public struct TOMLParseError: Error, LocalizedError, Sendable, Equatable {
    public let line: Int
    public let message: String

    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }

    public var errorDescription: String? {
        "TOML parse error at line \(line): \(message)"
    }
}

/// Practical TOML v1.0 parser, deterministic encoder, and syntax validator.
public enum TOMLCodec {
    public static func parse(_ text: String) throws -> ConfigValue {
        var parser = TOMLParser(text: text)
        return try parser.parseDocument()
    }

    public static func parse(_ data: Data) throws -> ConfigValue {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        return try parse(text)
    }

    public static func validate(_ text: String) -> SyntaxValidationResult {
        do {
            _ = try parse(text)
            return .valid
        } catch let error as TOMLParseError {
            return SyntaxValidationResult(isValid: false, message: error.message, line: error.line)
        } catch {
            return SyntaxValidationResult(isValid: false, message: error.localizedDescription)
        }
    }

    public static func encode(_ value: ConfigValue) -> String {
        guard case let .object(root) = value else {
            return ""
        }
        var lines: [String] = []
        emitTable(root, path: [], into: &lines)
        let joined = lines.joined(separator: "\n")
        return joined.isEmpty ? "" : joined + "\n"
    }

    public static func formatKey(_ raw: String) -> String {
        if !raw.isEmpty && raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) {
            return raw
        }
        return escapeBasicString(raw)
    }

    public static func formatInlineValue(_ value: ConfigValue) -> String {
        switch value {
        case let .string(s):
            return escapeBasicString(s)
        case let .int(i):
            return String(i)
        case let .double(d):
            if d.isNaN { return "nan" }
            if d.isInfinite { return d > 0 ? "inf" : "-inf" }
            return String(d)
        case let .bool(b):
            return b ? "true" : "false"
        case let .date(date):
            return escapeBasicString(ISO8601DateFormatter().string(from: date))
        case let .data(data):
            return escapeBasicString(data.base64EncodedString())
        case .null:
            return "\"\""
        case let .array(items):
            let formatted = items.map { formatInlineValue($0) }.joined(separator: ", ")
            return "[\(formatted)]"
        case let .object(dict):
            let pairs = dict.keys.sorted().compactMap { key -> String? in
                guard let v = dict[key], !(v == .null) else { return nil }
                return "\(formatKey(key)) = \(formatInlineValue(v))"
            }
            return "{ \(pairs.joined(separator: ", ")) }"
        }
    }

    private static func emitTable(_ dict: [String: ConfigValue], path: [String], into lines: inout [String]) {
        let sortedKeys = dict.keys.sorted()

        var scalarKeys: [String] = []
        var subtableKeys: [String] = []
        var arrayOfTablesKeys: [String] = []

        for key in sortedKeys {
            guard let val = dict[key], !(val == .null) else { continue }
            switch val {
            case .object:
                subtableKeys.append(key)
            case let .array(items) where !items.isEmpty && items.allSatisfy({ if case .object = $0 { return true } else { return false } }):
                arrayOfTablesKeys.append(key)
            default:
                scalarKeys.append(key)
            }
        }

        if !path.isEmpty && (!scalarKeys.isEmpty || (subtableKeys.isEmpty && arrayOfTablesKeys.isEmpty)) {
            if !lines.isEmpty { lines.append("") }
            lines.append("[\(path.map(formatKey).joined(separator: "."))]")
        }

        for key in scalarKeys {
            if let val = dict[key] {
                lines.append("\(formatKey(key)) = \(formatInlineValue(val))")
            }
        }

        for key in subtableKeys {
            if case let .object(sub) = dict[key] {
                emitTable(sub, path: path + [key], into: &lines)
            }
        }

        for key in arrayOfTablesKeys {
            if case let .array(items) = dict[key] {
                let itemPath = path + [key]
                for item in items {
                    if case let .object(sub) = item {
                        if !lines.isEmpty { lines.append("") }
                        lines.append("[[\(itemPath.map(formatKey).joined(separator: "."))]]")
                        emitArrayTableBody(sub, path: itemPath, into: &lines)
                    }
                }
            }
        }
    }

    private static func emitArrayTableBody(_ dict: [String: ConfigValue], path: [String], into lines: inout [String]) {
        let sortedKeys = dict.keys.sorted()
        for key in sortedKeys {
            guard let val = dict[key], !(val == .null) else { continue }
            if case .object = val { continue }
            lines.append("\(formatKey(key)) = \(formatInlineValue(val))")
        }
        for key in sortedKeys {
            if case let .object(sub) = dict[key] {
                emitTable(sub, path: path + [key], into: &lines)
            }
        }
    }

    static func escapeBasicString(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}

/// Surgical TOML section editor that preserves unrelated comments and tables when modifying a specific table section.
public enum TOMLSectionEditor {
    /// Upserts `[a.b.c]` with the given key-values while keeping surrounding comments & other tables intact.
    public static func upsertTableSection(
        in text: String,
        tablePath: [String],
        values: [String: ConfigValue]
    ) throws -> String {
        guard !tablePath.isEmpty else {
            throw TOMLParseError(line: 1, message: "Table path cannot be empty")
        }
        _ = try TOMLCodec.parse(text)

        let headerLine = "[\(tablePath.map(TOMLCodec.formatKey).joined(separator: "."))]"
        var bodyLines: [String] = [headerLine]
        for key in values.keys.sorted() {
            guard let val = values[key], !(val == .null) else { continue }
            if case .object = val {
                continue
            }
            bodyLines.append("\(TOMLCodec.formatKey(key)) = \(TOMLCodec.formatInlineValue(val))")
        }
        // Append nested subtables (e.g. env under [mcp_servers.foo.env])
        for key in values.keys.sorted() {
            if case let .object(sub) = values[key] {
                let subHeader = "[\((tablePath + [key]).map(TOMLCodec.formatKey).joined(separator: "."))]"
                bodyLines.append("")
                bodyLines.append(subHeader)
                for subKey in sub.keys.sorted() {
                    if let subVal = sub[subKey], !(subVal == .null) {
                        bodyLines.append("\(TOMLCodec.formatKey(subKey)) = \(TOMLCodec.formatInlineValue(subVal))")
                    }
                }
            }
        }

        let lines = splitLinesPreservingStructure(text)
        let filtered = removingSectionLines(from: lines, matchingPrefix: tablePath)

        var output = filtered
        if let last = output.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
            output.append("")
        }
        output.append(contentsOf: bodyLines)

        let result = output.joined(separator: "\n") + "\n"
        _ = try TOMLCodec.parse(result)
        return result
    }

    /// Removes `[a.b.c]` and any nested child tables `[a.b.c.*]` from TOML text.
    public static func removeTableSection(in text: String, tablePath: [String]) throws -> String {
        guard !tablePath.isEmpty else {
            throw TOMLParseError(line: 1, message: "Table path cannot be empty")
        }
        _ = try TOMLCodec.parse(text)

        let lines = splitLinesPreservingStructure(text)
        let filtered = removingSectionLines(from: lines, matchingPrefix: tablePath)
        let joined = filtered.joined(separator: "\n").trimmingCharacters(in: .newlines)
        let result = joined.isEmpty ? "" : joined + "\n"
        _ = try TOMLCodec.parse(result)
        return result
    }

    /// Sets a top-level `key = value` before the first `[table]` header, preserving comments and sections.
    public static func setTopLevelValue(
        in text: String,
        key: String,
        value: ConfigValue
    ) throws -> String {
        _ = try TOMLCodec.parse(text)
        let formattedLine = "\(TOMLCodec.formatKey(key)) = \(TOMLCodec.formatInlineValue(value))"
        var lines = splitLinesPreservingStructure(text)

        var firstHeaderIndex: Int?
        var replaced = false
        for idx in lines.indices {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("[") {
                firstHeaderIndex = idx
                break
            }
            if let eqIdx = trimmed.firstIndex(of: "=") {
                let lhs = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                if let parsedPath = try? TOMLParser.parseKeyPathString(lhs),
                   parsedPath == [key] {
                    lines[idx] = formattedLine
                    replaced = true
                    break
                }
            }
        }

        if !replaced {
            if let headerIdx = firstHeaderIndex {
                var insertAt = headerIdx
                while insertAt > 0 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    insertAt -= 1
                }
                lines.insert(formattedLine, at: insertAt)
                if insertAt + 1 < lines.count && !lines[insertAt + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.insert("", at: insertAt + 1)
                }
            } else {
                lines.append(formattedLine)
            }
        }

        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        let result = joined.isEmpty ? "" : joined + "\n"
        _ = try TOMLCodec.parse(result)
        return result
    }

    private static func splitLinesPreservingStructure(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func removingSectionLines(from lines: [String], matchingPrefix prefix: [String]) -> [String] {
        var result: [String] = []
        var skipping = false
        var inMultilineString: String?

        for line in lines {
            if let delimiter = inMultilineString {
                if !skipping { result.append(line) }
                if line.contains(delimiter) {
                    inMultilineString = nil
                }
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && !trimmed.hasPrefix("#") {
                if let headerPath = parseHeaderPath(from: trimmed) {
                    if headerPath.count >= prefix.count && Array(headerPath.prefix(prefix.count)) == prefix {
                        skipping = true
                        continue
                    } else {
                        skipping = false
                    }
                }
            }

            if !skipping {
                result.append(line)
            }

            // Track naive multiline string boundaries to avoid mistaking `[...]` inside `"""..."""` for a table header
            if trimmed.contains("\"\"\"") {
                let count = trimmed.components(separatedBy: "\"\"\"").count - 1
                if count % 2 == 1 { inMultilineString = "\"\"\"" }
            } else if trimmed.contains("'''") {
                let count = trimmed.components(separatedBy: "'''").count - 1
                if count % 2 == 1 { inMultilineString = "'''" }
            }
        }

        // Collapse excessive trailing blank lines
        while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            result.removeLast()
        }
        return result
    }

    private static func parseHeaderPath(from trimmedLine: String) -> [String]? {
        var s = trimmedLine
        if s.hasPrefix("[[") {
            s.removeFirst(2)
            guard let endIdx = findClosingHeader(in: s, doubleBracket: true) else { return nil }
            let inner = String(s[..<endIdx])
            return try? TOMLParser.parseKeyPathString(inner)
        } else if s.hasPrefix("[") {
            s.removeFirst(1)
            guard let endIdx = findClosingHeader(in: s, doubleBracket: false) else { return nil }
            let inner = String(s[..<endIdx])
            return try? TOMLParser.parseKeyPathString(inner)
        }
        return nil
    }

    private static func findClosingHeader(in text: String, doubleBracket: Bool) -> String.Index? {
        var inBasic = false
        var inLiteral = false
        var escaped = false
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inBasic {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inBasic = false
                }
            } else if inLiteral {
                if ch == "'" {
                    inLiteral = false
                }
            } else {
                if ch == "\"" {
                    inBasic = true
                } else if ch == "'" {
                    inLiteral = true
                } else if ch == "]" {
                    if doubleBracket {
                        let next = text.index(after: idx)
                        if next < text.endIndex && text[next] == "]" {
                            return idx
                        }
                    } else {
                        return idx
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}

// MARK: - TOML Parser Implementation

private struct TOMLParser {
    private let chars: [Character]
    private var index: Int = 0
    private var line: Int = 1

    private var root: [String: ConfigValue] = [:]
    private var currentTablePath: [String] = []
    private var currentArrayTablePath: [String]?
    private var explicitTables: Set<[String]> = []
    private var definedKeys: Set<[String]> = []

    init(text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        self.chars = Array(normalized)
    }

    static func parseKeyPathString(_ str: String) throws -> [String] {
        var p = TOMLParser(text: str)
        let path = try p.parseKeyPath()
        p.skipHorizontalWhitespace()
        if !p.isAtEnd {
            throw TOMLParseError(line: p.line, message: "Unexpected trailing characters in key path")
        }
        return path
    }

    mutating func parseDocument() throws -> ConfigValue {
        while !isAtEnd {
            skipWhitespaceAndComments()
            if isAtEnd { break }

            if peek() == "[" {
                try parseTableHeader()
                skipHorizontalWhitespace()
                skipCommentIfPresent()
                try expectNewlineOrEOF()
            } else {
                let keyPath = try parseKeyPath()
                skipHorizontalWhitespace()
                guard peek() == "=" else {
                    throw TOMLParseError(line: line, message: "Expected '=' after key")
                }
                advance()
                skipHorizontalWhitespace()
                let value = try parseValue()
                skipHorizontalWhitespace()
                skipCommentIfPresent()
                try expectNewlineOrEOF()

                try assignKeyValue(relativePath: keyPath, value: value)
            }
        }
        return .object(root)
    }

    // MARK: - Table Headers & Assignment

    private mutating func parseTableHeader() throws {
        advance() // consume '['
        let isArrayOfTables = peek() == "["
        if isArrayOfTables { advance() }

        skipHorizontalWhitespace()
        let path = try parseKeyPath()
        skipHorizontalWhitespace()

        if isArrayOfTables {
            guard peek() == "]", peek(offset: 1) == "]" else {
                throw TOMLParseError(line: line, message: "Expected ']]' to close array of tables header")
            }
            advance()
            advance()
            try beginArrayOfTables(at: path)
        } else {
            guard peek() == "]" else {
                throw TOMLParseError(line: line, message: "Expected ']' to close table header")
            }
            advance()
            try beginStandardTable(at: path)
        }
    }

    private mutating func beginStandardTable(at path: [String]) throws {
        if explicitTables.contains(path) {
            throw TOMLParseError(line: line, message: "Duplicate table [\(path.joined(separator: "."))]")
        }
        explicitTables.insert(path)
        currentTablePath = path
        currentArrayTablePath = nil
        try ensureTableExists(at: path)
    }

    private mutating func beginArrayOfTables(at path: [String]) throws {
        var existing = getValue(at: path)
        if existing == nil {
            setValue(.array([.object([:])]), at: path)
        } else if case var .array(arr) = existing {
            arr.append(.object([:]))
            setValue(.array(arr), at: path)
            existing = .array(arr)
        } else {
            throw TOMLParseError(line: line, message: "Key '\(path.joined(separator: "."))' is already defined as a non-array")
        }
        currentTablePath = path
        currentArrayTablePath = path
    }

    private mutating func ensureTableExists(at path: [String]) throws {
        var current = root
        var prefix: [String] = []
        for segment in path {
            prefix.append(segment)
            if let existing = current[segment] {
                switch existing {
                case let .object(sub):
                    current = sub
                case let .array(arr):
                    if let last = arr.last, case let .object(sub) = last {
                        current = sub
                    } else {
                        throw TOMLParseError(line: line, message: "Cannot reopen non-table key '\(prefix.joined(separator: "."))'")
                    }
                default:
                    throw TOMLParseError(line: line, message: "Key '\(prefix.joined(separator: "."))' is not a table")
                }
            } else {
                setValue(.object([:]), at: prefix)
                current = [:]
            }
        }
    }

    private mutating func assignKeyValue(relativePath: [String], value: ConfigValue) throws {
        let fullPath = currentTablePath + relativePath
        if currentArrayTablePath == nil {
            if definedKeys.contains(fullPath) {
                throw TOMLParseError(line: line, message: "Duplicate key '\(fullPath.joined(separator: "."))'")
            }
            definedKeys.insert(fullPath)
        }
        try setValueCheckingConflicts(value, at: fullPath)
    }

    private mutating func setValueCheckingConflicts(_ value: ConfigValue, at path: [String]) throws {
        root = try settingRecursive(in: root, path: path, value: value, depth: 0)
    }

    private func settingRecursive(
        in dict: [String: ConfigValue],
        path: [String],
        value: ConfigValue,
        depth: Int
    ) throws -> [String: ConfigValue] {
        var copy = dict
        let key = path[depth]
        if depth == path.count - 1 {
            if let existing = copy[key], case .object = existing, case .object = value {
                // Allow keeping subtable when already initialized
                copy[key] = value
            } else if copy[key] != nil && currentArrayTablePath == nil {
                throw TOMLParseError(line: line, message: "Key '\(path.joined(separator: "."))' conflicts with existing definition")
            } else {
                copy[key] = value
            }
            return copy
        }

        if let existing = copy[key] {
            switch existing {
            case let .object(sub):
                copy[key] = .object(try settingRecursive(in: sub, path: path, value: value, depth: depth + 1))
            case var .array(arr) where !arr.isEmpty:
                if case let .object(lastSub) = arr[arr.count - 1] {
                    arr[arr.count - 1] = .object(try settingRecursive(in: lastSub, path: path, value: value, depth: depth + 1))
                    copy[key] = .array(arr)
                } else {
                    throw TOMLParseError(line: line, message: "Cannot traverse non-table array element at '\(key)'")
                }
            default:
                throw TOMLParseError(line: line, message: "Cannot traverse non-table key '\(key)'")
            }
        } else {
            copy[key] = .object(try settingRecursive(in: [:], path: path, value: value, depth: depth + 1))
        }
        return copy
    }

    private func getValue(at path: [String]) -> ConfigValue? {
        ConfigValue.object(root).value(atPathSegments: path)
    }

    private mutating func setValue(_ value: ConfigValue, at path: [String]) {
        if case let .object(updated) = ConfigValue.object(root).setting(value, atPathSegments: path) {
            root = updated
        }
    }

    // MARK: - Keys

    private mutating func parseKeyPath() throws -> [String] {
        var segments: [String] = []
        segments.append(try parseSingleKey())
        while true {
            skipHorizontalWhitespace()
            if peek() == "." {
                advance()
                skipHorizontalWhitespace()
                segments.append(try parseSingleKey())
            } else {
                break
            }
        }
        return segments
    }

    private mutating func parseSingleKey() throws -> String {
        guard let ch = peek() else {
            throw TOMLParseError(line: line, message: "Expected key")
        }
        if ch == "\"" {
            return try parseBasicString()
        }
        if ch == "'" {
            return try parseLiteralString()
        }
        var key = ""
        while let c = peek(), isBareKeyChar(c) {
            key.append(c)
            advance()
        }
        if key.isEmpty {
            throw TOMLParseError(line: line, message: "Invalid or empty key")
        }
        return key
    }

    private func isBareKeyChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
    }

    // MARK: - Values

    private mutating func parseValue() throws -> ConfigValue {
        guard let ch = peek() else {
            throw TOMLParseError(line: line, message: "Expected value")
        }
        if ch == "\"" {
            if peek(offset: 1) == "\"" && peek(offset: 2) == "\"" {
                return .string(try parseMultilineBasicString())
            }
            return .string(try parseBasicString())
        }
        if ch == "'" {
            if peek(offset: 1) == "'" && peek(offset: 2) == "'" {
                return .string(try parseMultilineLiteralString())
            }
            return .string(try parseLiteralString())
        }
        if ch == "[" {
            return try parseArray()
        }
        if ch == "{" {
            return try parseInlineTable()
        }
        return try parseScalarToken()
    }

    private mutating func parseBasicString() throws -> String {
        advance() // opening '"'
        var out = ""
        while let ch = peek() {
            if ch == "\"" {
                advance()
                return out
            }
            if ch == "\n" || ch == "\r" {
                throw TOMLParseError(line: line, message: "Unterminated basic string")
            }
            if ch == "\\" {
                advance()
                out.append(try parseEscapeSequence())
            } else {
                out.append(ch)
                advance()
            }
        }
        throw TOMLParseError(line: line, message: "Unterminated basic string")
    }

    private mutating func parseMultilineBasicString() throws -> String {
        advance(); advance(); advance() // consume """
        if peek() == "\n" { advance() }

        var out = ""
        while !isAtEnd {
            if peek() == "\"" && peek(offset: 1) == "\"" && peek(offset: 2) == "\"" {
                var quoteCount = 0
                while peek() == "\"" && quoteCount < 5 {
                    advance()
                    quoteCount += 1
                }
                if quoteCount > 3 {
                    out += String(repeating: "\"", count: quoteCount - 3)
                }
                return out
            }
            guard let ch = peek() else { break }
            if ch == "\\" {
                advance()
                if peek() == "\n" || peek() == " " || peek() == "\t" {
                    // Line-ending backslash trims newline and following whitespace
                    var sawNewline = false
                    while let w = peek(), w == " " || w == "\t" || w == "\n" {
                        if w == "\n" { sawNewline = true }
                        advance()
                    }
                    if !sawNewline {
                        throw TOMLParseError(line: line, message: "Invalid escape sequence in multiline string")
                    }
                } else {
                    out.append(try parseEscapeSequence())
                }
            } else {
                out.append(ch)
                advance()
            }
        }
        throw TOMLParseError(line: line, message: "Unterminated multiline basic string")
    }

    private mutating func parseLiteralString() throws -> String {
        advance() // opening '\''
        var out = ""
        while let ch = peek() {
            if ch == "'" {
                advance()
                return out
            }
            if ch == "\n" || ch == "\r" {
                throw TOMLParseError(line: line, message: "Unterminated literal string")
            }
            out.append(ch)
            advance()
        }
        throw TOMLParseError(line: line, message: "Unterminated literal string")
    }

    private mutating func parseMultilineLiteralString() throws -> String {
        advance(); advance(); advance() // consume '''
        if peek() == "\n" { advance() }

        var out = ""
        while !isAtEnd {
            if peek() == "'" && peek(offset: 1) == "'" && peek(offset: 2) == "'" {
                var quoteCount = 0
                while peek() == "'" && quoteCount < 5 {
                    advance()
                    quoteCount += 1
                }
                if quoteCount > 3 {
                    out += String(repeating: "'", count: quoteCount - 3)
                }
                return out
            }
            guard let ch = peek() else { break }
            out.append(ch)
            advance()
        }
        throw TOMLParseError(line: line, message: "Unterminated multiline literal string")
    }

    private mutating func parseEscapeSequence() throws -> Character {
        guard let esc = peek() else {
            throw TOMLParseError(line: line, message: "Unexpected EOF in escape sequence")
        }
        advance()
        switch esc {
        case "\"": return "\""
        case "\\": return "\\"
        case "b": return "\u{08}"
        case "f": return "\u{0C}"
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "u":
            return try parseUnicodeEscape(digits: 4)
        case "U":
            return try parseUnicodeEscape(digits: 8)
        default:
            throw TOMLParseError(line: line, message: "Invalid escape character '\\\(esc)'")
        }
    }

    private mutating func parseUnicodeEscape(digits: Int) throws -> Character {
        var hex = ""
        for _ in 0..<digits {
            guard let ch = peek(), ch.isHexDigit else {
                throw TOMLParseError(line: line, message: "Invalid unicode escape")
            }
            hex.append(ch)
            advance()
        }
        guard let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) else {
            throw TOMLParseError(line: line, message: "Invalid unicode scalar 0x\(hex)")
        }
        return Character(scalar)
    }

    private mutating func parseArray() throws -> ConfigValue {
        advance() // '['
        var items: [ConfigValue] = []
        while true {
            skipWhitespaceAndComments()
            if peek() == "]" {
                advance()
                return .array(items)
            }
            if isAtEnd {
                throw TOMLParseError(line: line, message: "Unterminated array")
            }
            items.append(try parseValue())
            skipWhitespaceAndComments()
            if peek() == "," {
                advance()
                continue
            } else if peek() == "]" {
                advance()
                return .array(items)
            } else {
                throw TOMLParseError(line: line, message: "Expected ',' or ']' in array")
            }
        }
    }

    private mutating func parseInlineTable() throws -> ConfigValue {
        advance() // '{'
        var dict: [String: ConfigValue] = [:]
        while true {
            skipHorizontalWhitespace()
            if peek() == "}" {
                advance()
                return .object(dict)
            }
            if isAtEnd || peek() == "\n" {
                throw TOMLParseError(line: line, message: "Unterminated inline table")
            }
            let keyPath = try parseKeyPath()
            skipHorizontalWhitespace()
            guard peek() == "=" else {
                throw TOMLParseError(line: line, message: "Expected '=' in inline table")
            }
            advance()
            skipHorizontalWhitespace()
            let val = try parseValue()
            if case let .object(updated) = ConfigValue.object(dict).setting(val, atPathSegments: keyPath) {
                dict = updated
            }
            skipHorizontalWhitespace()
            if peek() == "," {
                advance()
                continue
            } else if peek() == "}" {
                advance()
                return .object(dict)
            } else {
                throw TOMLParseError(line: line, message: "Expected ',' or '}' in inline table")
            }
        }
    }

    private mutating func parseScalarToken() throws -> ConfigValue {
        var token = ""
        while let ch = peek(), ch != "\n", ch != "#", ch != ",", ch != "]", ch != "}", ch != " ", ch != "\t" {
            token.append(ch)
            advance()
        }
        if token.isEmpty {
            throw TOMLParseError(line: line, message: "Expected value")
        }

        if token == "true" { return .bool(true) }
        if token == "false" { return .bool(false) }
        if token == "inf" || token == "+inf" { return .double(.infinity) }
        if token == "-inf" { return .double(-.infinity) }
        if token == "nan" || token == "+nan" || token == "-nan" { return .double(.nan) }

        // ISO/RFC3339 date/time tokens (e.g. 1979-05-27T07:32:00Z)
        if looksLikeTOMLDateTime(token) {
            return .string(token)
        }

        let cleaned = token.replacingOccurrences(of: "_", with: "")
        if cleaned.hasPrefix("0x"), let v = Int64(cleaned.dropFirst(2), radix: 16) {
            return .int(v)
        }
        if cleaned.hasPrefix("0o"), let v = Int64(cleaned.dropFirst(2), radix: 8) {
            return .int(v)
        }
        if cleaned.hasPrefix("0b"), let v = Int64(cleaned.dropFirst(2), radix: 2) {
            return .int(v)
        }
        if !cleaned.contains(".") && !cleaned.contains("e") && !cleaned.contains("E") {
            if let intVal = Int64(cleaned) {
                return .int(intVal)
            }
        }
        if let doubleVal = Double(cleaned) {
            return .double(doubleVal)
        }

        throw TOMLParseError(line: line, message: "Invalid value '\(token)'")
    }

    private func looksLikeTOMLDateTime(_ token: String) -> Bool {
        let pattern = #"^\d{4}-\d{2}-\d{2}([Tt ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?([Zz]|[+-]\d{2}:\d{2})?)?$|^\d{2}:\d{2}(:\d{2}(\.\d+)?)?$"#
        return token.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: - Lexer Helpers

    private var isAtEnd: Bool {
        index >= chars.count
    }

    private func peek(offset: Int = 0) -> Character? {
        let target = index + offset
        guard target >= 0 && target < chars.count else { return nil }
        return chars[target]
    }

    private mutating func advance() {
        guard index < chars.count else { return }
        if chars[index] == "\n" {
            line += 1
        }
        index += 1
    }

    private mutating func skipHorizontalWhitespace() {
        while let ch = peek(), ch == " " || ch == "\t" {
            advance()
        }
    }

    private mutating func skipWhitespaceAndComments() {
        while let ch = peek() {
            if ch == " " || ch == "\t" || ch == "\n" {
                advance()
            } else if ch == "#" {
                skipCommentIfPresent()
            } else {
                break
            }
        }
    }

    private mutating func skipCommentIfPresent() {
        guard peek() == "#" else { return }
        while let ch = peek(), ch != "\n" {
            advance()
        }
    }

    private mutating func expectNewlineOrEOF() throws {
        if isAtEnd { return }
        if peek() == "\n" {
            advance()
            return
        }
        throw TOMLParseError(line: line, message: "Expected newline or comment after expression")
    }
}
