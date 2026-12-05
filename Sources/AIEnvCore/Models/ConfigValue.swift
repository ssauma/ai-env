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
        let chars = Array(text)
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

    public static func validate(_ text: String) -> SyntaxValidationResult {
        guard let data = text.data(using: .utf8) else {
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
