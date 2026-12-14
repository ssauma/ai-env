import Foundation

public struct DetectedSecretFinding: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let keyOrPattern: String
    public let lineNumber: Int?
    public let maskedPreview: String

    public init(
        id: String? = nil,
        path: String,
        keyOrPattern: String,
        lineNumber: Int? = nil,
        maskedPreview: String
    ) {
        self.id = id ?? "\(path)::\(lineNumber ?? 0)::\(keyOrPattern)"
        self.path = path
        self.keyOrPattern = keyOrPattern
        self.lineNumber = lineNumber
        self.maskedPreview = maskedPreview
    }
}

public enum SecretRedactor {
    public static let redactedPlaceholder = "<REDACTED>"

    public static let builtinKeyPatterns: [String] = [
        "*api_key*",
        "*apikey*",
        "*api-key*",
        "*token*",
        "*secret*",
        "*password*",
        "*passwd*",
        "*credential*",
        "*private_key*",
        "*privatekey*",
        "authorization",
        "x-api-key",
        "oauthAccount*"
    ]

    public static func isSensitiveKey(_ key: String, path: String = "", extraPatterns: [String] = []) -> Bool {
        let allPatterns = builtinKeyPatterns + extraPatterns
        if PathUtilities.matchesAnyPattern(key, patterns: allPatterns, caseInsensitive: true) {
            return true
        }
        if !path.isEmpty && PathUtilities.matchesAnyPattern(path, patterns: allPatterns, caseInsensitive: true) {
            return true
        }
        return false
    }

    public static func isPlaceholderOrEnvReference(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == redactedPlaceholder {
            return true
        }
        if trimmed.hasPrefix("${") && trimmed.hasSuffix("}") && trimmed.count > 3 {
            return true
        }
        if trimmed.hasPrefix("$") && !trimmed.contains(" ") && trimmed.count >= 2 {
            return true
        }
        return false
    }

    public static func looksLikeSecretValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isPlaceholderOrEnvReference(trimmed) else { return false }
        guard trimmed.count >= 12 else { return false }

        let prefixes = [
            "sk-", "sk_live_", "sk_test_",
            "ghp_", "gho_", "ghu_", "ghs_", "github_pat_",
            "AIza",
            "xoxb-", "xoxp-", "xoxa-", "xoxr-", "xoxs-",
            "npm_", "AKIA"
        ]
        if prefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return true
        }
        if trimmed.lowercased().hasPrefix("bearer ") && trimmed.count >= 18 {
            return true
        }
        // JWT heuristic (header.payload.signature)
        if trimmed.hasPrefix("eyJ") && trimmed.split(separator: ".").count == 3 && !trimmed.contains(" ") {
            return true
        }
        return false
    }

    public static func maskPreview(_ rawSecret: String) -> String {
        let trimmed = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else {
            return redactedPlaceholder
        }
        return "\(trimmed.prefix(4))...\(redactedPlaceholder)"
    }

    /// Redacts inline API tokens, JWTs, AWS keys, Bearer headers, and key-value secrets in arbitrary text (markdown, JSONC, TOML, YAML, .env).
    public static func redactInlineSecrets(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        // 1. Redact explicit token patterns (never touching env placeholders)
        let tokenPattern = #"(?:sk_live_[A-Za-z0-9_]{8,}|sk_test_[A-Za-z0-9_]{8,}|sk-[A-Za-z0-9_\-]{12,}|gh[pous]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,}|AIza[0-9A-Za-z\-_]{16,}|xox[bpars]-[A-Za-z0-9\-]{10,}|npm_[A-Za-z0-9]{10,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_\-]{6,}\.[A-Za-z0-9_\-]{6,}\.[A-Za-z0-9_\-]{6,})"#
        var result = replaceRegexMatches(in: text, pattern: tokenPattern) { _ in redactedPlaceholder }

        // 2. Redact Authorization: Bearer <token>
        let bearerPattern = #"(?i)(Bearer[ \t]+)([^\s"'\n\r;,`]{8,})"#
        result = replaceRegexMatches(in: result, pattern: bearerPattern) { groups in
            guard groups.count >= 3 else { return groups[0] }
            let val = groups[2]
            if isPlaceholderOrEnvReference(val) { return groups[0] }
            return groups[1] + redactedPlaceholder
        }

        // 3. Redact key-value secrets line-by-line (JSON, TOML, ENV, YAML)
        let lines = result.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let redactedLines = lines.map { redactKeyValueSecretsInLine($0) }
        return redactedLines.joined(separator: "\n")
    }

    /// Scans `text` for hardcoded tokens and key-value secrets, returning findings with masked previews (never full secret values).
    public static func detectSecretFindings(
        in text: String,
        path: String,
        format: ConfigFormat
    ) -> [DetectedSecretFinding] {
        guard !text.isEmpty else { return [] }
        var findings: [DetectedSecretFinding] = []
        var seenKeys: Set<String> = []

        func appendFinding(keyOrPattern: String, lineNumber: Int?, rawSecret: String) {
            let dedupKey = "\(lineNumber ?? 0)::\(keyOrPattern)"
            guard seenKeys.insert(dedupKey).inserted else { return }
            findings.append(DetectedSecretFinding(
                path: path,
                keyOrPattern: keyOrPattern,
                lineNumber: lineNumber,
                maskedPreview: maskPreview(rawSecret)
            ))
        }

        let tokenPatterns: [(name: String, pattern: String)] = [
            ("Stripe Secret Key", #"sk_(?:live|test)_[A-Za-z0-9_]{8,}"#),
            ("OpenAI / Anthropic API Key", #"sk-[A-Za-z0-9_\-]{12,}"#),
            ("GitHub Token", #"(?:gh[pous]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,})"#),
            ("Google API Key", #"AIza[0-9A-Za-z\-_]{16,}"#),
            ("Slack Token", #"xox[bpars]-[A-Za-z0-9\-]{10,}"#),
            ("npm Token", #"npm_[A-Za-z0-9]{10,}"#),
            ("AWS Access Key ID", #"AKIA[0-9A-Z]{16}"#),
            ("JWT Token", #"eyJ[A-Za-z0-9_\-]{6,}\.[A-Za-z0-9_\-]{6,}\.[A-Za-z0-9_\-]{6,}"#),
            ("Bearer Token", #"(?i)Bearer[ \t]+([^\s"'\n\r;,`]{8,})"#)
        ]

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        for (idx, line) in lines.enumerated() {
            let lineNum = idx + 1
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            for spec in tokenPatterns {
                if let regex = try? NSRegularExpression(pattern: spec.pattern) {
                    for match in regex.matches(in: line, range: fullRange) {
                        if match.numberOfRanges >= 2, match.range(at: 1).location != NSNotFound {
                            let captured = nsLine.substring(with: match.range(at: 1))
                            if isPlaceholderOrEnvReference(captured) {
                                continue
                            }
                        }
                        let matched = nsLine.substring(with: match.range)
                        appendFinding(keyOrPattern: spec.name, lineNumber: lineNum, rawSecret: matched)
                    }
                }
            }

            for kv in extractSensitiveKeyValues(fromLine: line) {
                appendFinding(keyOrPattern: kv.key, lineNumber: lineNum, rawSecret: kv.value)
            }
        }

        // Also inspect structured JSON/TOML trees for sensitive keys not matched by line regex
        let parsed: ConfigValue?
        switch format {
        case .json:
            parsed = (try? JSONCodec.parse(text, allowJSONC: false)) ?? (try? JSONCodec.parse(text, allowJSONC: true))
        case .toml:
            parsed = try? TOMLCodec.parse(text)
        default:
            parsed = nil
        }

        if let parsed {
            let (_, paths) = redact(parsed)
            for keyPath in paths {
                if let leaf = parsed.value(atKeyPath: keyPath),
                   let rawStr = leaf.stringValue,
                   !isPlaceholderOrEnvReference(rawStr) {
                    let leafKey = keyPath.split(separator: ".").last.map(String.init) ?? keyPath
                    let matchedLine = lines.firstIndex(where: { $0.contains(leafKey) }).map { $0 + 1 }
                    let alreadyCovered = findings.contains { existing in
                        existing.keyOrPattern == keyPath || existing.keyOrPattern == leafKey
                    }
                    if !alreadyCovered {
                        appendFinding(keyOrPattern: keyPath, lineNumber: matchedLine, rawSecret: rawStr)
                    }
                }
            }
        }

        return findings
    }

    /// Redacts sensitive scalar values and subtrees in a `ConfigValue` tree, returning redacted key paths.
    public static func redact(
        _ value: ConfigValue,
        extraKeyPatterns: [String] = []
    ) -> (value: ConfigValue, redactedPaths: [String]) {
        var redactedPaths: [String] = []
        let output = redactRecursive(value, path: "", keyName: "", extraKeyPatterns: extraKeyPatterns, redactedPaths: &redactedPaths)
        return (output, redactedPaths)
    }

    private static func redactRecursive(
        _ value: ConfigValue,
        path: String,
        keyName: String,
        extraKeyPatterns: [String],
        redactedPaths: inout [String]
    ) -> ConfigValue {
        let keyIsSensitive = !keyName.isEmpty && isSensitiveKey(keyName, path: path, extraPatterns: extraKeyPatterns)

        switch value {
        case let .string(str):
            if str == redactedPlaceholder || isPlaceholderOrEnvReference(str) {
                return .string(str)
            }
            if keyIsSensitive || looksLikeSecretValue(str) {
                redactedPaths.append(path.isEmpty ? keyName : path)
                return .string(redactedPlaceholder)
            }
            return .string(str)

        case .int, .double, .bool, .date, .data, .null:
            if keyIsSensitive {
                redactedPaths.append(path.isEmpty ? keyName : path)
                return .string(redactedPlaceholder)
            }
            return value

        case let .array(items):
            if keyIsSensitive {
                redactedPaths.append(path.isEmpty ? keyName : path)
                return .array(items.map { _ in .string(redactedPlaceholder) })
            }
            return .array(items.enumerated().map { idx, item in
                let childPath = path.isEmpty ? "[\(idx)]" : "\(path)[\(idx)]"
                return redactRecursive(item, path: childPath, keyName: "", extraKeyPatterns: extraKeyPatterns, redactedPaths: &redactedPaths)
            })

        case let .object(dict):
            var result: [String: ConfigValue] = [:]
            for key in dict.keys.sorted() {
                guard let child = dict[key] else { continue }
                let childPath = path.isEmpty ? key : "\(path).\(key)"
                if keyIsSensitive {
                    // Preserve structure keys, redact values inside sensitive container
                    result[key] = redactAllLeaves(child, path: childPath, redactedPaths: &redactedPaths)
                } else {
                    result[key] = redactRecursive(child, path: childPath, keyName: key, extraKeyPatterns: extraKeyPatterns, redactedPaths: &redactedPaths)
                }
            }
            return .object(result)
        }
    }

    private static func redactAllLeaves(
        _ value: ConfigValue,
        path: String,
        redactedPaths: inout [String]
    ) -> ConfigValue {
        switch value {
        case let .object(dict):
            var out: [String: ConfigValue] = [:]
            for key in dict.keys.sorted() {
                if let child = dict[key] {
                    out[key] = redactAllLeaves(child, path: "\(path).\(key)", redactedPaths: &redactedPaths)
                }
            }
            return .object(out)
        case let .array(items):
            return .array(items.enumerated().map { idx, item in
                redactAllLeaves(item, path: "\(path)[\(idx)]", redactedPaths: &redactedPaths)
            })
        case .null:
            return .null
        default:
            redactedPaths.append(path)
            return .string(redactedPlaceholder)
        }
    }

    /// Merges an incoming (possibly redacted) `ConfigValue` with the existing local `ConfigValue`,
    /// preserving existing local secret values wherever `incoming` contains `"<REDACTED>"`.
    public static func mergePreservingLocalSecrets(incoming: ConfigValue, existingLocal: ConfigValue?) -> ConfigValue {
        guard let existingLocal else { return incoming }

        switch (incoming, existingLocal) {
        case let (.string(str), _) where str == redactedPlaceholder:
            return existingLocal

        case let (.object(inDict), .object(exDict)):
            var merged: [String: ConfigValue] = [:]
            for (k, v) in inDict {
                merged[k] = mergePreservingLocalSecrets(incoming: v, existingLocal: exDict[k])
            }
            return .object(merged)

        case let (.array(inArr), .array(exArr)):
            return .array(inArr.enumerated().map { idx, item in
                let existingItem = idx < exArr.count ? exArr[idx] : nil
                return mergePreservingLocalSecrets(incoming: item, existingLocal: existingItem)
            })

        default:
            return incoming
        }
    }

    // MARK: - Private Inline Redaction & Detection Helpers

    private static let sensitiveKeyRegexFragment = #"[A-Za-z0-9_.\-]*(?:api[_-]?key|apikey|token|secret|password|passwd|credential|private[_-]?key|authorization|x-api-key)[A-Za-z0-9_.\-]*"#
    private static let sensitiveQuotedOrBareKeyFragment = #"(?:"[^"\n]*(?:api[_-]?key|apikey|token|secret|password|passwd|credential|private[_-]?key|authorization|x-api-key)[^"\n]*"|'[^'\n]*(?:api[_-]?key|apikey|token|secret|password|passwd|credential|private[_-]?key|authorization|x-api-key)[^'\n]*'|\#(sensitiveKeyRegexFragment))"#

    private static func replaceRegexMatches(
        in text: String,
        pattern: String,
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            let replacement = transform(groups)
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static func redactKeyValueSecretsInLine(_ line: String) -> String {
        var out = line

        // JSON / JSONC: "key": "value"
        let jsonPattern = #"("(?:[^"\\]*(?:api[_-]?key|apikey|token|secret|password|passwd|credential|private[_-]?key|authorization|x-api-key)[^"\\]*)"\s*:\s*")([^"\n]*)(")"#
        out = replaceRegexMatches(in: out, pattern: "(?i)" + jsonPattern) { groups in
            guard groups.count >= 4 else { return groups[0] }
            let val = groups[2]
            if isPlaceholderOrEnvReference(val) { return groups[0] }
            return groups[1] + redactedPlaceholder + groups[3]
        }

        // TOML / ENV / INI: key = value or export KEY=value
        let eqPattern = #"(?i)^([ \t]*(?:export[ \t]+)?\#(sensitiveQuotedOrBareKeyFragment)[ \t]*=[ \t]*)(?:"([^"\n]*)"|'([^'\n]*)'|([^\s#\n]+))"#
        out = replaceRegexMatches(in: out, pattern: eqPattern) { groups in
            guard groups.count >= 5 else { return groups[0] }
            let prefix = groups[1]
            let doubleVal = groups[2]
            let singleVal = groups[3]
            let bareVal = groups[4]

            if !doubleVal.isEmpty {
                return isPlaceholderOrEnvReference(doubleVal) ? groups[0] : "\(prefix)\"\(redactedPlaceholder)\""
            }
            if !singleVal.isEmpty {
                return isPlaceholderOrEnvReference(singleVal) ? groups[0] : "\(prefix)'\(redactedPlaceholder)'"
            }
            if !bareVal.isEmpty {
                let lower = bareVal.lowercased()
                if isPlaceholderOrEnvReference(bareVal) || lower == "true" || lower == "false" || lower == "null" {
                    return groups[0]
                }
                return "\(prefix)\(redactedPlaceholder)"
            }
            return groups[0]
        }

        // YAML / HTTP header: key: value
        let colonPattern = #"(?i)^([ \t]*(?:-\s+)?(?:\#(sensitiveKeyRegexFragment))[ \t]*:[ \t]*)(?:"([^"\n]*)"|'([^'\n]*)'|([^\s#\n][^#\n]*?))([ \t]*(?:#.*)?)$"#
        out = replaceRegexMatches(in: out, pattern: colonPattern) { groups in
            guard groups.count >= 6 else { return groups[0] }
            let prefix = groups[1]
            let doubleVal = groups[2]
            let singleVal = groups[3]
            let bareVal = groups[4].trimmingCharacters(in: .whitespaces)
            let suffix = groups[5]

            if !doubleVal.isEmpty {
                return isPlaceholderOrEnvReference(doubleVal) ? groups[0] : "\(prefix)\"\(redactedPlaceholder)\"\(suffix)"
            }
            if !singleVal.isEmpty {
                return isPlaceholderOrEnvReference(singleVal) ? groups[0] : "\(prefix)'\(redactedPlaceholder)'\(suffix)"
            }
            if !bareVal.isEmpty {
                let lower = bareVal.lowercased()
                if isPlaceholderOrEnvReference(bareVal) || lower == "true" || lower == "false" || lower == "null" || lower == "~" || lower.hasPrefix("[") || lower.hasPrefix("{") {
                    return groups[0]
                }
                return "\(prefix)\(redactedPlaceholder)\(suffix)"
            }
            return groups[0]
        }

        return out
    }

    private static func extractSensitiveKeyValues(fromLine line: String) -> [(key: String, value: String)] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
            return []
        }

        var results: [(key: String, value: String)] = []
        let ns = line as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // JSON "key": "value" (collect all matches on the line)
        let jsonPattern = #"(?i)"([^"\\]*(?:api[_-]?key|apikey|token|secret|password|passwd|credential|private[_-]?key|authorization|x-api-key)[^"\\]*)"\s*:\s*"([^"\n]+)""#
        if let regex = try? NSRegularExpression(pattern: jsonPattern) {
            for match in regex.matches(in: line, range: fullRange) {
                let key = ns.substring(with: match.range(at: 1))
                let val = ns.substring(with: match.range(at: 2))
                if !isPlaceholderOrEnvReference(val) {
                    results.append((key, val))
                }
            }
        }

        // TOML / ENV: key = value
        let eqPattern = #"(?i)^[ \t]*(?:export[ \t]+)?(\#(sensitiveQuotedOrBareKeyFragment))[ \t]*=[ \t]*(?:"([^"\n]*)"|'([^'\n]*)'|([^\s#\n]+))"#
        if let regex = try? NSRegularExpression(pattern: eqPattern),
           let match = regex.firstMatch(in: line, range: fullRange) {
            let key = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let d = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
            let s = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
            let b = match.range(at: 4).location == NSNotFound ? "" : ns.substring(with: match.range(at: 4))
            let val = !d.isEmpty ? d : (!s.isEmpty ? s : b)
            let lower = val.lowercased()
            if !val.isEmpty && !isPlaceholderOrEnvReference(val) && lower != "true" && lower != "false" && lower != "null" {
                results.append((key, val))
            }
        }

        // YAML / Header: key: value
        let colonPattern = #"(?i)^[ \t]*(?:-\s+)?(\#(sensitiveKeyRegexFragment))[ \t]*:[ \t]*(?:"([^"\n]*)"|'([^'\n]*)'|([^\s#\n][^#\n]*?))[ \t]*(?:#.*)?$"#
        if let regex = try? NSRegularExpression(pattern: colonPattern),
           let match = regex.firstMatch(in: line, range: fullRange) {
            let key = ns.substring(with: match.range(at: 1))
            let d = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
            let s = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
            let b = match.range(at: 4).location == NSNotFound ? "" : ns.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            let val = !d.isEmpty ? d : (!s.isEmpty ? s : b)
            let lower = val.lowercased()
            if !val.isEmpty && !isPlaceholderOrEnvReference(val) && lower != "true" && lower != "false" && lower != "null" && lower != "~" && !val.hasPrefix("[") && !val.hasPrefix("{") {
                results.append((key, val))
            }
        }

        return results
    }
}
