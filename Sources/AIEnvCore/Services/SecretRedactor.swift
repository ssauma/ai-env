import Foundation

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

    public static func looksLikeSecretValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12 else { return false }
        let prefixes = ["sk-", "sk_live_", "sk_test_", "ghp_", "gho_", "ghu_", "ghs_", "github_pat_", "AIza", "xoxb-", "xoxp-", "npm_", "AKIA"]
        if prefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return true
        }
        // JWT heuristic (header.payload.signature)
        if trimmed.hasPrefix("eyJ") && trimmed.split(separator: ".").count == 3 && !trimmed.contains(" ") {
            return true
        }
        return false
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
            if str == redactedPlaceholder {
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
}
