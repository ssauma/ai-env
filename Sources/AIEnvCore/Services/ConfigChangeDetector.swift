import CryptoKit
import Foundation

public enum ConfigChangeType: String, Codable, Sendable, Equatable, Hashable {
    case added
    case modified
    case removed

    public var displayName: String {
        switch self {
        case .added: return "Added"
        case .modified: return "Modified"
        case .removed: return "Removed"
        }
    }
}

public enum ConfigChangeCategory: String, Codable, Sendable, Equatable, Hashable {
    case mcpServer
    case skill
    case ruleOrInstruction
    case settings
    case projectConfig

    public var displayName: String {
        switch self {
        case .mcpServer: return "MCP Server"
        case .skill: return "Skill"
        case .ruleOrInstruction: return "Rule / Instruction"
        case .settings: return "Settings"
        case .projectConfig: return "Project Config"
        }
    }
}

public struct DetectedConfigChange: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let detectedAt: Date
    public let changeType: ConfigChangeType
    public let category: ConfigChangeCategory
    public let toolId: String
    public let toolName: String
    public let scopeLabel: String
    public let name: String
    public let path: String?
    public let detail: String

    public init(
        id: String? = nil,
        detectedAt: Date = Date(),
        changeType: ConfigChangeType,
        category: ConfigChangeCategory,
        toolId: String,
        toolName: String,
        scopeLabel: String,
        name: String,
        path: String? = nil,
        detail: String
    ) {
        self.id = id ?? "\(changeType.rawValue)::\(category.rawValue)::\(scopeLabel)::\(toolId)::\(name)::\(path ?? "")"
        self.detectedAt = detectedAt
        self.changeType = changeType
        self.category = category
        self.toolId = toolId
        self.toolName = toolName
        self.scopeLabel = scopeLabel
        self.name = name
        self.path = path
        self.detail = detail
    }
}

public struct EnvironmentFingerprint: Sendable, Equatable {
    public struct MCPRecord: Sendable, Equatable {
        public let toolId: String
        public let toolName: String
        public let scopeLabel: String
        public let name: String
        public let sourcePath: String
        public let signature: String
    }

    public struct AssetRecord: Sendable, Equatable {
        public let toolId: String
        public let toolName: String
        public let kind: ConfigItemKind
        public let name: String
        public let path: String
        public let signature: String
    }

    public struct FileRecord: Sendable, Equatable {
        public let category: ConfigChangeCategory
        public let toolId: String
        public let toolName: String
        public let scopeLabel: String
        public let label: String
        public let path: String
        public let contentHash: String
    }

    public let mcpRecords: [String: MCPRecord]
    public let assetRecords: [String: AssetRecord]
    public let fileRecords: [String: FileRecord]
    public let projectPaths: [String: String]

    public init(
        mcpRecords: [String: MCPRecord] = [:],
        assetRecords: [String: AssetRecord] = [:],
        fileRecords: [String: FileRecord] = [:],
        projectPaths: [String: String] = [:]
    ) {
        self.mcpRecords = mcpRecords
        self.assetRecords = assetRecords
        self.fileRecords = fileRecords
        self.projectPaths = projectPaths
    }
}

public enum ConfigChangeDetector {
    public static func fingerprint(
        userScan: ScanResult,
        projectScan: ProjectScopeScanResult
    ) -> EnvironmentFingerprint {
        var mcps: [String: EnvironmentFingerprint.MCPRecord] = [:]
        var assets: [String: EnvironmentFingerprint.AssetRecord] = [:]
        var files: [String: EnvironmentFingerprint.FileRecord] = [:]
        var projects: [String: String] = [:]

        // 1. User-level MCP servers
        for entry in userScan.mcpServers {
            let key = "User::\(entry.toolId)::\(entry.sourceItemId)::\(entry.name)"
            mcps[key] = EnvironmentFingerprint.MCPRecord(
                toolId: entry.toolId,
                toolName: entry.toolName,
                scopeLabel: "User",
                name: entry.name,
                sourcePath: entry.sourcePath,
                signature: entry.comparisonSignature + "|envKeys=" + entry.env.keys.sorted().joined(separator: ",")
            )
        }

        // 2. User-level directory assets (skills, rules, agents, hooks) and config/instruction files
        let dirKinds: Set<ConfigItemKind> = [.skills, .rules, .agents, .hooks]
        for tool in userScan.installedTools {
            for item in tool.items where item.exists {
                if item.isDirectory && dirKinds.contains(item.rule.kind) {
                    for child in item.children {
                        let sig: String
                        if child.symlinkInfo.isSymlink {
                            sig = "link:\(child.symlinkInfo.target ?? ""):\(child.symlinkInfo.isBroken)"
                        } else {
                            let ts = child.modifiedAt?.timeIntervalSince1970 ?? 0
                            sig = "local:\(child.size):\(Int64(ts))"
                        }
                        let key = "\(tool.id)::\(item.rule.kind.rawValue)::\(child.name)"
                        assets[key] = EnvironmentFingerprint.AssetRecord(
                            toolId: tool.id,
                            toolName: tool.rule.name,
                            kind: item.rule.kind,
                            name: child.name,
                            path: child.resolvedURL.path,
                            signature: sig
                        )
                    }
                    continue
                }

                // Never include auth files in change digests
                guard item.rule.kind != .auth, !item.isDirectory else { continue }
                let category: ConfigChangeCategory = (item.rule.kind == .rules || item.rule.kind == .hooks)
                    ? .ruleOrInstruction
                    : .settings

                if let hash = hashScannedItem(item) {
                    let key = "User::\(tool.id)::\(item.rule.id)"
                    files[key] = EnvironmentFingerprint.FileRecord(
                        category: category,
                        toolId: tool.id,
                        toolName: tool.rule.name,
                        scopeLabel: "User",
                        label: item.rule.label,
                        path: item.rule.path,
                        contentHash: hash
                    )
                }
            }
        }

        // 3. Project-level configs, MCPs & active projects
        for project in projectScan.projects where project.directoryExists {
            projects[project.path] = project.name

            for entry in project.mcpServers {
                let key = "Project::\(project.path)::\(entry.toolId)::\(entry.name)"
                mcps[key] = EnvironmentFingerprint.MCPRecord(
                    toolId: entry.toolId,
                    toolName: entry.toolName,
                    scopeLabel: project.name,
                    name: entry.name,
                    sourcePath: entry.sourcePath,
                    signature: entry.comparisonSignature + "|envKeys=" + entry.env.keys.sorted().joined(separator: ",")
                )
            }

            for pItem in project.items where pItem.format != .directory {
                let hash = hashProjectItem(pItem)
                let cat: ConfigChangeCategory = (pItem.kind == .rules) ? .ruleOrInstruction : .projectConfig
                let key = "Project::\(project.path)::\(pItem.relativePath)"
                files[key] = EnvironmentFingerprint.FileRecord(
                    category: cat,
                    toolId: pItem.toolId,
                    toolName: pItem.toolName,
                    scopeLabel: project.name,
                    label: pItem.relativePath,
                    path: pItem.resolvedURL.path,
                    contentHash: hash
                )
            }
        }

        return EnvironmentFingerprint(
            mcpRecords: mcps,
            assetRecords: assets,
            fileRecords: files,
            projectPaths: projects
        )
    }

    public static func diff(
        previous: EnvironmentFingerprint,
        current: EnvironmentFingerprint,
        detectedAt: Date = Date()
    ) -> [DetectedConfigChange] {
        var changes: [DetectedConfigChange] = []

        // 1. MCP Servers
        for (key, cur) in current.mcpRecords {
            if let prev = previous.mcpRecords[key] {
                if prev.signature != cur.signature {
                    changes.append(DetectedConfigChange(
                        detectedAt: detectedAt,
                        changeType: .modified,
                        category: .mcpServer,
                        toolId: cur.toolId,
                        toolName: cur.toolName,
                        scopeLabel: cur.scopeLabel,
                        name: cur.name,
                        path: cur.sourcePath,
                        detail: "MCP server '\(cur.name)' configuration changed in \(cur.toolName)."
                    ))
                }
            } else {
                changes.append(DetectedConfigChange(
                    detectedAt: detectedAt,
                    changeType: .added,
                    category: .mcpServer,
                    toolId: cur.toolId,
                    toolName: cur.toolName,
                    scopeLabel: cur.scopeLabel,
                    name: cur.name,
                    path: cur.sourcePath,
                    detail: "New MCP server '\(cur.name)' added in \(cur.toolName)."
                ))
            }
        }
        for (key, prev) in previous.mcpRecords where current.mcpRecords[key] == nil {
            changes.append(DetectedConfigChange(
                detectedAt: detectedAt,
                changeType: .removed,
                category: .mcpServer,
                toolId: prev.toolId,
                toolName: prev.toolName,
                scopeLabel: prev.scopeLabel,
                name: prev.name,
                path: prev.sourcePath,
                detail: "MCP server '\(prev.name)' removed from \(prev.toolName)."
            ))
        }

        // 2. Skills, rules, agents, hooks entries
        for (key, cur) in current.assetRecords {
            let cat: ConfigChangeCategory = (cur.kind == .skills) ? .skill : .ruleOrInstruction
            if let prev = previous.assetRecords[key] {
                if prev.signature != cur.signature {
                    changes.append(DetectedConfigChange(
                        detectedAt: detectedAt,
                        changeType: .modified,
                        category: cat,
                        toolId: cur.toolId,
                        toolName: cur.toolName,
                        scopeLabel: "User",
                        name: cur.name,
                        path: cur.path,
                        detail: "\(cur.kind.displayName) '\(cur.name)' updated in \(cur.toolName)."
                    ))
                }
            } else {
                changes.append(DetectedConfigChange(
                    detectedAt: detectedAt,
                    changeType: .added,
                    category: cat,
                    toolId: cur.toolId,
                    toolName: cur.toolName,
                    scopeLabel: "User",
                    name: cur.name,
                    path: cur.path,
                    detail: "New \(cur.kind.displayName.lowercased()) '\(cur.name)' added in \(cur.toolName)."
                ))
            }
        }
        for (key, prev) in previous.assetRecords where current.assetRecords[key] == nil {
            let cat: ConfigChangeCategory = (prev.kind == .skills) ? .skill : .ruleOrInstruction
            changes.append(DetectedConfigChange(
                detectedAt: detectedAt,
                changeType: .removed,
                category: cat,
                toolId: prev.toolId,
                toolName: prev.toolName,
                scopeLabel: "User",
                name: prev.name,
                path: prev.path,
                detail: "\(prev.kind.displayName) '\(prev.name)' removed from \(prev.toolName)."
            ))
        }

        // 3. Config & instruction files
        for (key, cur) in current.fileRecords {
            if let prev = previous.fileRecords[key] {
                if prev.contentHash != cur.contentHash {
                    changes.append(DetectedConfigChange(
                        detectedAt: detectedAt,
                        changeType: .modified,
                        category: cur.category,
                        toolId: cur.toolId,
                        toolName: cur.toolName,
                        scopeLabel: cur.scopeLabel,
                        name: cur.label,
                        path: cur.path,
                        detail: "Configuration '\(cur.label)' changed (\(cur.scopeLabel) / \(cur.toolName))."
                    ))
                }
            } else {
                changes.append(DetectedConfigChange(
                    detectedAt: detectedAt,
                    changeType: .added,
                    category: cur.category,
                    toolId: cur.toolId,
                    toolName: cur.toolName,
                    scopeLabel: cur.scopeLabel,
                    name: cur.label,
                    path: cur.path,
                    detail: "New configuration file '\(cur.label)' added (\(cur.scopeLabel) / \(cur.toolName))."
                ))
            }
        }
        for (key, prev) in previous.fileRecords where current.fileRecords[key] == nil {
            changes.append(DetectedConfigChange(
                detectedAt: detectedAt,
                changeType: .removed,
                category: prev.category,
                toolId: prev.toolId,
                toolName: prev.toolName,
                scopeLabel: prev.scopeLabel,
                name: prev.label,
                path: prev.path,
                detail: "Configuration file '\(prev.label)' removed (\(prev.scopeLabel) / \(prev.toolName))."
            ))
        }

        // Sort: added first, modified next, removed last
        return changes.sorted { lhs, rhs in
            let lPrio = sortPriority(lhs.changeType)
            let rPrio = sortPriority(rhs.changeType)
            if lPrio != rPrio { return lPrio < rPrio }
            return lhs.name.lowercased() < rhs.name.lowercased()
        }
    }

    public static func buildAssessmentNotes(for changes: [DetectedConfigChange]) -> String {
        guard !changes.isEmpty else { return "" }
        let lines = changes.prefix(25).map { change -> String in
            let pathNote = change.path.map { " [\($0)]" } ?? ""
            return "- [\(change.changeType.displayName.uppercased()) | \(change.category.displayName)] \(change.toolName) (\(change.scopeLabel)): \(change.name)\(pathNote) — \(change.detail)"
        }.joined(separator: "\n")

        return """
        FOCUS ON RECENTLY ADDED OR MODIFIED ENVIRONMENT ITEMS:
        The live watcher detected the following recent changes in the user's AI environment:
        \(lines)

        Please specifically evaluate:
        1. Security & safety (new MCP commands, endpoints, hook scripts, permission changes, token handling).
        2. Redundancy, drift, or conflicts with the existing User/Project settings, MCP servers, or skills.
        3. Concrete optimization or centralization recommendations for these newly added/changed items.
        """
    }

    // MARK: - Hashing Helpers

    private static func hashScannedItem(_ item: ScannedItem) -> String? {
        if let parsed = item.parsedValue {
            let cleaned = stripVolatileKeys(parsed, patterns: item.rule.volatileKeys)
            if let data = try? JSONCodec.encode(cleaned, prettyPrinted: false) {
                return sha256Hex(data)
            }
        }
        if let rawData = try? Data(contentsOf: item.resolvedURL) {
            return sha256Hex(rawData)
        }
        return nil
    }

    private static func hashProjectItem(_ item: ProjectConfigItem) -> String {
        if let parsed = item.parsedValue,
           let data = try? JSONCodec.encode(parsed, prettyPrinted: false) {
            return sha256Hex(data)
        }
        if let rawData = try? Data(contentsOf: item.resolvedURL) {
            return sha256Hex(rawData)
        }
        return "\(item.size):\(Int64(item.modifiedAt?.timeIntervalSince1970 ?? 0))"
    }

    private static func stripVolatileKeys(_ value: ConfigValue, patterns: [String]) -> ConfigValue {
        guard !patterns.isEmpty else { return value }
        guard case let .object(dict) = value else { return value }
        var filtered: [String: ConfigValue] = [:]
        for (k, v) in dict {
            if PathUtilities.matchesAnyPattern(k, patterns: patterns, caseInsensitive: true) {
                continue
            }
            filtered[k] = v
        }
        return .object(filtered)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sortPriority(_ type: ConfigChangeType) -> Int {
        switch type {
        case .added: return 0
        case .modified: return 1
        case .removed: return 2
        }
    }
}
