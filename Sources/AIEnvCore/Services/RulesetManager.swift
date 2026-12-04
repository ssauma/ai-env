import Foundation

public enum RulesetError: Error, LocalizedError, Sendable {
    case bundledRulesetMissing
    case unsupportedSchemaVersion(Int)
    case invalidRulesetVersion(String)
    case duplicateToolId(String)
    case emptyToolList
    case historyEntryNotFound(String)
    case invalidRemoteResponse

    public var errorDescription: String? {
        switch self {
        case .bundledRulesetMissing:
            return "Bundled builtin-ruleset.json could not be found in application resources."
        case let .unsupportedSchemaVersion(v):
            return "Unsupported ruleset schemaVersion \(v). Expected \(Ruleset.supportedSchemaVersion)."
        case let .invalidRulesetVersion(v):
            return "Invalid ruleset SemVer version '\(v)'."
        case let .duplicateToolId(id):
            return "Duplicate tool id '\(id)' in ruleset."
        case .emptyToolList:
            return "Ruleset must contain at least one tool definition."
        case let .historyEntryNotFound(name):
            return "Ruleset history file '\(name)' not found."
        case .invalidRemoteResponse:
            return "Failed to fetch a valid ruleset payload from remote URL."
        }
    }
}

public final class RulesetManager: Sendable {
    public let storageDirectory: URL

    private var activeRulesetURL: URL { storageDirectory.appendingPathComponent("active.json") }
    private var pinnedFlagURL: URL { storageDirectory.appendingPathComponent(".pinned") }
    private var userOverridesURL: URL { storageDirectory.appendingPathComponent("user-overrides.json") }
    private var historyDirectory: URL { storageDirectory.appendingPathComponent("history", isDirectory: true) }

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            self.storageDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".ai-env/rulesets", isDirectory: true)
        }
    }

    // MARK: - Loading & Merging

    public func loadBundledRuleset() throws -> Ruleset {
        let url = CoreResourceBundle.findResourceURL(name: "builtin-ruleset", extension: "json", subdirectory: "rulesets")
            ?? CoreResourceBundle.findResourceURL(name: "builtin-ruleset", extension: "json")
        guard let url else {
            throw RulesetError.bundledRulesetMissing
        }
        let data = try Data(contentsOf: url)
        return try decodeAndValidate(data: data)
    }

    public func loadActiveBaseRuleset() throws -> (ruleset: Ruleset, bundledVersion: String, sourceDescription: String, isPinned: Bool) {
        let bundled = try loadBundledRuleset()
        let isPinned = FileManager.default.fileExists(atPath: pinnedFlagURL.path)

        if FileManager.default.fileExists(atPath: activeRulesetURL.path),
           let data = try? Data(contentsOf: activeRulesetURL),
           let installed = try? decodeAndValidate(data: data) {
            if isPinned {
                return (installed, bundled.rulesetVersion, installed.sourceURL ?? "Rolled-back local ruleset", true)
            }
            if let installedVer = SemVer(installed.rulesetVersion),
               let bundledVer = SemVer(bundled.rulesetVersion),
               installedVer >= bundledVer {
                return (installed, bundled.rulesetVersion, installed.sourceURL ?? "Installed ruleset", false)
            }
        }

        return (bundled, bundled.rulesetVersion, "Built-in ruleset", false)
    }

    public func loadEffectiveRuleset() throws -> EffectiveRuleset {
        let (base, bundledVersion, sourceDescription, isPinned) = try loadActiveBaseRuleset()
        let overrides = loadUserOverrides()

        let disabledSet = Set(overrides.disabledToolIds)
        var mergedTools: [ToolRule] = base.tools.map { tool in
            let extraItems = overrides.extraItemsByToolId[tool.id] ?? []
            let combinedItems = mergeItems(base: tool.items, extra: extraItems)
            let isEnabled = tool.enabled && !disabledSet.contains(tool.id)
            return ToolRule(
                id: tool.id,
                name: tool.name,
                provider: tool.provider,
                category: tool.category,
                symbolName: tool.symbolName,
                detectPaths: tool.detectPaths,
                items: combinedItems,
                mcpExtractors: tool.mcpExtractors,
                summaryExtractors: tool.summaryExtractors,
                secretRules: tool.secretRules,
                notes: tool.notes,
                enabled: isEnabled
            )
        }

        for custom in overrides.customTools {
            let isEnabled = custom.enabled && !disabledSet.contains(custom.id)
            let adjusted = ToolRule(
                id: custom.id,
                name: custom.name,
                provider: custom.provider,
                category: custom.category,
                symbolName: custom.symbolName,
                detectPaths: custom.detectPaths,
                items: custom.items,
                mcpExtractors: custom.mcpExtractors,
                summaryExtractors: custom.summaryExtractors,
                secretRules: custom.secretRules,
                notes: custom.notes,
                enabled: isEnabled
            )
            if let idx = mergedTools.firstIndex(where: { $0.id == custom.id }) {
                mergedTools[idx] = adjusted
            } else {
                mergedTools.append(adjusted)
            }
        }

        let overrideCount = overrides.disabledToolIds.count
            + overrides.customTools.count
            + overrides.extraItemsByToolId.values.reduce(0) { $0 + $1.count }

        return EffectiveRuleset(
            tools: mergedTools,
            activeVersion: base.rulesetVersion,
            bundledVersion: bundledVersion,
            sourceDescription: sourceDescription,
            overrideCount: overrideCount,
            isPinned: isPinned,
            updatedAt: base.updatedAt
        )
    }

    // MARK: - Validation, Update & Rollback

    public func decodeAndValidate(data: Data) throws -> Ruleset {
        let decoder = JSONDecoder()
        let ruleset = try decoder.decode(Ruleset.self, from: data)
        guard ruleset.schemaVersion == Ruleset.supportedSchemaVersion else {
            throw RulesetError.unsupportedSchemaVersion(ruleset.schemaVersion)
        }
        guard SemVer(ruleset.rulesetVersion) != nil else {
            throw RulesetError.invalidRulesetVersion(ruleset.rulesetVersion)
        }
        guard !ruleset.tools.isEmpty else {
            throw RulesetError.emptyToolList
        }
        var seenIds: Set<String> = []
        for tool in ruleset.tools {
            if !seenIds.insert(tool.id).inserted {
                throw RulesetError.duplicateToolId(tool.id)
            }
        }
        return ruleset
    }

    public func previewUpdate(from data: Data) throws -> RulesetDiffSummary {
        let incoming = try decodeAndValidate(data: data)
        let (current, _, _, _) = try loadActiveBaseRuleset()

        let currentById = Dictionary(uniqueKeysWithValues: current.tools.map { ($0.id, $0) })
        let incomingById = Dictionary(uniqueKeysWithValues: incoming.tools.map { ($0.id, $0) })

        let added = incoming.tools.filter { currentById[$0.id] == nil }.map(\.name).sorted()
        let removed = current.tools.filter { incomingById[$0.id] == nil }.map(\.name).sorted()
        let updated = incoming.tools.compactMap { tool -> String? in
            guard let existing = currentById[tool.id], existing != tool else { return nil }
            return tool.name
        }.sorted()

        let currentVer = SemVer(current.rulesetVersion) ?? SemVer(major: 0, minor: 0, patch: 0)
        let incomingVer = SemVer(incoming.rulesetVersion) ?? SemVer(major: 0, minor: 0, patch: 0)

        return RulesetDiffSummary(
            currentVersion: current.rulesetVersion,
            incomingVersion: incoming.rulesetVersion,
            addedTools: added,
            removedTools: removed,
            updatedTools: updated,
            isUpgrade: incomingVer > currentVer
        )
    }

    @discardableResult
    public func installRuleset(data: Data, sourceURL: String? = nil, pinVersion: Bool = false) throws -> Ruleset {
        var incoming = try decodeAndValidate(data: data)
        if let sourceURL {
            incoming = Ruleset(
                schemaVersion: incoming.schemaVersion,
                rulesetVersion: incoming.rulesetVersion,
                updatedAt: incoming.updatedAt,
                sourceURL: sourceURL,
                description: incoming.description,
                tools: incoming.tools
            )
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)

        // Archive currently active ruleset before overwriting
        if let (current, _, _, _) = try? loadActiveBaseRuleset() {
            try archiveToHistory(current)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(incoming)
        try encoded.write(to: activeRulesetURL, options: .atomic)

        if pinVersion {
            try Data("pinned".utf8).write(to: pinnedFlagURL, options: .atomic)
        } else if FileManager.default.fileExists(atPath: pinnedFlagURL.path) {
            try? FileManager.default.removeItem(at: pinnedFlagURL)
        }

        return incoming
    }

    public func fetchRemoteRuleset(url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RulesetError.invalidRemoteResponse
        }
        _ = try decodeAndValidate(data: data)
        return data
    }

    public func listHistory() -> [RulesetHistoryEntry] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: historyDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [RulesetHistoryEntry] = []
        let decoder = JSONDecoder()
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let ruleset = try? decoder.decode(Ruleset.self, from: data) {
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let date = (attrs?[.modificationDate] as? Date) ?? Date()
                entries.append(RulesetHistoryEntry(
                    id: url.lastPathComponent,
                    version: ruleset.rulesetVersion,
                    installedAt: date,
                    sourceURL: ruleset.sourceURL,
                    fileName: url.lastPathComponent
                ))
            }
        }
        return entries.sorted { $0.installedAt > $1.installedAt }
    }

    @discardableResult
    public func rollback(to entry: RulesetHistoryEntry) throws -> Ruleset {
        let targetURL = historyDirectory.appendingPathComponent(entry.fileName)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw RulesetError.historyEntryNotFound(entry.fileName)
        }
        let data = try Data(contentsOf: targetURL)
        return try installRuleset(data: data, sourceURL: entry.sourceURL, pinVersion: true)
    }

    @discardableResult
    public func resetToBundled() throws -> Ruleset {
        let bundled = try loadBundledRuleset()
        if let (current, _, _, _) = try? loadActiveBaseRuleset() {
            try? FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
            try? archiveToHistory(current)
        }
        if FileManager.default.fileExists(atPath: activeRulesetURL.path) {
            try FileManager.default.removeItem(at: activeRulesetURL)
        }
        if FileManager.default.fileExists(atPath: pinnedFlagURL.path) {
            try FileManager.default.removeItem(at: pinnedFlagURL)
        }
        return bundled
    }

    public func exportEffectiveRuleset() throws -> Data {
        let effective = try loadEffectiveRuleset()
        let exported = Ruleset(
            schemaVersion: Ruleset.supportedSchemaVersion,
            rulesetVersion: effective.activeVersion,
            updatedAt: effective.updatedAt,
            sourceURL: effective.sourceDescription,
            description: "Exported effective AIEnv ruleset",
            tools: effective.tools
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(exported)
    }

    // MARK: - User Overrides

    public func loadUserOverrides() -> UserRulesetOverrides {
        guard FileManager.default.fileExists(atPath: userOverridesURL.path),
              let data = try? Data(contentsOf: userOverridesURL),
              let decoded = try? JSONDecoder().decode(UserRulesetOverrides.self, from: data) else {
            return .empty
        }
        return decoded
    }

    public func saveUserOverrides(_ overrides: UserRulesetOverrides) throws {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(overrides)
        try data.write(to: userOverridesURL, options: .atomic)
    }

    // MARK: - Private Helpers

    private func mergeItems(base: [ConfigItemRule], extra: [ConfigItemRule]) -> [ConfigItemRule] {
        var result = base
        for item in extra {
            if let idx = result.firstIndex(where: { $0.id == item.id }) {
                result[idx] = item
            } else {
                result.append(item)
            }
        }
        return result
    }

    private func archiveToHistory(_ ruleset: Ruleset) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        let safeVersion = ruleset.rulesetVersion.replacingOccurrences(of: "/", with: "-")
        let filename = "\(stamp)-v\(safeVersion)-\(UUID().uuidString.prefix(6)).json"
        let dest = historyDirectory.appendingPathComponent(filename)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(ruleset)
        try data.write(to: dest, options: .atomic)
    }
}
