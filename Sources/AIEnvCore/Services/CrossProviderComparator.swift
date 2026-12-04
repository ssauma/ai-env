import Foundation

public struct ComparisonToolColumn: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let provider: String
    public let symbolName: String

    public init(id: String, name: String, provider: String, symbolName: String) {
        self.id = id
        self.name = name
        self.provider = provider
        self.symbolName = symbolName
    }
}

public struct SettingsComparisonRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let valuesByToolId: [String: String]
    public let hasDifference: Bool

    public init(id: String, label: String, valuesByToolId: [String: String], hasDifference: Bool) {
        self.id = id
        self.label = label
        self.valuesByToolId = valuesByToolId
        self.hasDifference = hasDifference
    }
}

public struct SettingsComparisonMatrix: Sendable, Equatable {
    public let columns: [ComparisonToolColumn]
    public let rows: [SettingsComparisonRow]

    public init(columns: [ComparisonToolColumn], rows: [SettingsComparisonRow]) {
        self.columns = columns
        self.rows = rows
    }

    public static let empty = SettingsComparisonMatrix(columns: [], rows: [])
}

public enum MCPCellState: Sendable, Equatable {
    case present(MCPServerEntry)
    case disabled(MCPServerEntry)
    case missing

    public var entry: MCPServerEntry? {
        switch self {
        case let .present(e), let .disabled(e): return e
        case .missing: return nil
        }
    }
}

public struct MCPComparisonRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let serverName: String
    public let cellsByToolId: [String: MCPCellState]
    public let hasConfigConflict: Bool
    public let isPartialCoverage: Bool

    public var hasDrift: Bool {
        hasConfigConflict || isPartialCoverage
    }

    public init(
        serverName: String,
        cellsByToolId: [String: MCPCellState],
        hasConfigConflict: Bool,
        isPartialCoverage: Bool
    ) {
        self.id = serverName
        self.serverName = serverName
        self.cellsByToolId = cellsByToolId
        self.hasConfigConflict = hasConfigConflict
        self.isPartialCoverage = isPartialCoverage
    }
}

public struct MCPComparisonMatrix: Sendable, Equatable {
    public let columns: [ComparisonToolColumn]
    public let rows: [MCPComparisonRow]

    public init(columns: [ComparisonToolColumn], rows: [MCPComparisonRow]) {
        self.columns = columns
        self.rows = rows
    }

    public static let empty = MCPComparisonMatrix(columns: [], rows: [])
}

public enum AssetCellState: Sendable, Equatable {
    case linked(target: String)
    case localCopy
    case brokenLink(target: String)
    case missing
}

public struct AssetComparisonRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let assetName: String
    public let kind: ConfigItemKind
    public let cellsByToolId: [String: AssetCellState]
    public let hasDrift: Bool

    public init(
        assetName: String,
        kind: ConfigItemKind,
        cellsByToolId: [String: AssetCellState],
        hasDrift: Bool
    ) {
        self.id = "\(kind.rawValue)::\(assetName)"
        self.assetName = assetName
        self.kind = kind
        self.cellsByToolId = cellsByToolId
        self.hasDrift = hasDrift
    }
}

public struct AssetComparisonMatrix: Sendable, Equatable {
    public let columns: [ComparisonToolColumn]
    public let rows: [AssetComparisonRow]

    public init(columns: [ComparisonToolColumn], rows: [AssetComparisonRow]) {
        self.columns = columns
        self.rows = rows
    }

    public static let empty = AssetComparisonMatrix(columns: [], rows: [])
}

public enum CrossProviderComparator {
    public static func buildSettingsMatrix(from scan: ScanResult) -> SettingsComparisonMatrix {
        let eligibleTools = scan.installedTools.filter { tool in
            !tool.rule.summaryExtractors.isEmpty || tool.items.contains(where: { $0.rule.kind == .rules && $0.rule.format == .markdown })
        }

        let columns = eligibleTools.map {
            ComparisonToolColumn(id: $0.id, name: $0.rule.name, provider: $0.rule.provider, symbolName: $0.rule.symbolName)
        }

        guard !columns.isEmpty else { return .empty }

        var rows: [SettingsComparisonRow] = []
        let standardFields: [SummaryField] = [.model, .reasoningEffort, .approvalPolicy, .sandboxMode, .theme, .language, .autoUpdate]

        for field in standardFields {
            var values: [String: String] = [:]
            var applicableCount = 0
            for tool in eligibleTools {
                if let extractor = tool.rule.summaryExtractors.first(where: { $0.field == field }) {
                    applicableCount += 1
                    if let item = tool.item(withId: extractor.itemId),
                       let val = item.parsedValue?.value(atKeyPath: extractor.keyPath) {
                        values[tool.id] = val.displayString
                    }
                }
            }
            guard !values.isEmpty else { continue }
            let distinct = Set(values.values)
            let hasDiff = distinct.count > 1 || (values.count < applicableCount)
            rows.append(SettingsComparisonRow(
                id: field.rawValue,
                label: field.displayName,
                valuesByToolId: values,
                hasDifference: hasDiff
            ))
        }

        // Custom summary fields
        let customLabels = Array(Set(eligibleTools.flatMap { $0.rule.summaryExtractors }.filter { $0.field == .custom }.compactMap(\.customLabel))).sorted()
        for label in customLabels {
            var values: [String: String] = [:]
            for tool in eligibleTools {
                if let extractor = tool.rule.summaryExtractors.first(where: { $0.field == .custom && $0.customLabel == label }),
                   let item = tool.item(withId: extractor.itemId),
                   let val = item.parsedValue?.value(atKeyPath: extractor.keyPath) {
                    values[tool.id] = val.displayString
                }
            }
            guard !values.isEmpty else { continue }
            rows.append(SettingsComparisonRow(
                id: "custom::\(label)",
                label: label,
                valuesByToolId: values,
                hasDifference: Set(values.values).count > 1
            ))
        }

        // Global instruction files row
        var instructionValues: [String: String] = [:]
        for tool in eligibleTools {
            if let ruleFile = tool.items.first(where: { $0.rule.kind == .rules && $0.rule.format == .markdown }) {
                if ruleFile.exists {
                    let filename = URL(fileURLWithPath: ruleFile.rule.path).lastPathComponent
                    instructionValues[tool.id] = "\(filename) (\(ByteCountFormatter.string(fromByteCount: ruleFile.size, countStyle: .file)))"
                } else {
                    instructionValues[tool.id] = "Not created"
                }
            }
        }
        if !instructionValues.isEmpty {
            let distinct = Set(instructionValues.values)
            rows.append(SettingsComparisonRow(
                id: "global-instructions",
                label: "Global Instructions",
                valuesByToolId: instructionValues,
                hasDifference: distinct.count > 1
            ))
        }

        return SettingsComparisonMatrix(columns: columns, rows: rows)
    }

    public static func buildMCPMatrix(from scan: ScanResult) -> MCPComparisonMatrix {
        let mcpTools = scan.installedTools.filter { !$0.rule.mcpExtractors.isEmpty }
        let columns = mcpTools.map {
            ComparisonToolColumn(id: $0.id, name: $0.rule.name, provider: $0.rule.provider, symbolName: $0.rule.symbolName)
        }
        guard !columns.isEmpty else { return .empty }

        let serversByName = Dictionary(grouping: scan.mcpServers, by: \.name)
        let sortedNames = serversByName.keys.sorted { $0.lowercased() < $1.lowercased() }

        let rows: [MCPComparisonRow] = sortedNames.map { serverName in
            let entries = serversByName[serverName] ?? []
            var cells: [String: MCPCellState] = [:]
            var signatures: Set<String> = []

            for tool in mcpTools {
                if let entry = entries.first(where: { $0.toolId == tool.id }) {
                    cells[tool.id] = entry.disabled ? .disabled(entry) : .present(entry)
                    signatures.insert(entry.comparisonSignature)
                } else {
                    cells[tool.id] = .missing
                }
            }

            let presentCount = entries.count
            let hasConflict = signatures.count > 1
            let isPartial = presentCount > 0 && presentCount < mcpTools.count

            return MCPComparisonRow(
                serverName: serverName,
                cellsByToolId: cells,
                hasConfigConflict: hasConflict,
                isPartialCoverage: isPartial
            )
        }

        return MCPComparisonMatrix(columns: columns, rows: rows)
    }

    public static func buildAssetMatrix(from scan: ScanResult) -> AssetComparisonMatrix {
        let assetKinds: Set<ConfigItemKind> = [.skills, .rules, .agents, .hooks]
        let assetTools = scan.installedTools.filter { tool in
            tool.items.contains { $0.exists && assetKinds.contains($0.rule.kind) }
        }
        let columns = assetTools.map {
            ComparisonToolColumn(id: $0.id, name: $0.rule.name, provider: $0.rule.provider, symbolName: $0.rule.symbolName)
        }
        guard !columns.isEmpty else { return .empty }

        struct AssetKey: Hashable {
            let kind: ConfigItemKind
            let name: String
        }

        var map: [AssetKey: [String: AssetCellState]] = [:]

        for tool in assetTools {
            for item in tool.items where item.exists && assetKinds.contains(item.rule.kind) {
                if item.isDirectory {
                    for child in item.children {
                        let key = AssetKey(kind: item.rule.kind, name: child.name)
                        let state: AssetCellState
                        if child.symlinkInfo.isSymlink {
                            if child.symlinkInfo.isBroken {
                                state = .brokenLink(target: child.symlinkInfo.target ?? "unknown")
                            } else {
                                state = .linked(target: child.symlinkInfo.target ?? "")
                            }
                        } else {
                            state = .localCopy
                        }
                        map[key, default: [:]][tool.id] = state
                    }
                } else {
                    let filename = URL(fileURLWithPath: item.rule.path).lastPathComponent
                    let key = AssetKey(kind: item.rule.kind, name: filename)
                    let state: AssetCellState = item.symlinkInfo.isSymlink
                        ? (item.symlinkInfo.isBroken
                            ? .brokenLink(target: item.symlinkInfo.target ?? "unknown")
                            : .linked(target: item.symlinkInfo.target ?? ""))
                        : .localCopy
                    map[key, default: [:]][tool.id] = state
                }
            }
        }

        let rows: [AssetComparisonRow] = map.keys
            .sorted {
                if $0.kind.rawValue == $1.kind.rawValue {
                    return $0.name.lowercased() < $1.name.lowercased()
                }
                return $0.kind.rawValue < $1.kind.rawValue
            }
            .map { key in
                var cells = map[key] ?? [:]
                for col in columns where cells[col.id] == nil {
                    cells[col.id] = .missing
                }

                let presentStates = cells.values.filter {
                    if case .missing = $0 { return false }
                    return true
                }
                let hasBroken = presentStates.contains {
                    if case .brokenLink = $0 { return true }
                    return false
                }
                let missingCount = cells.values.filter {
                    if case .missing = $0 { return true }
                    return false
                }.count
                // Drift if broken, or present in multiple tools with a mix of linked/localCopy, or skills missing in other skill-capable tools
                let hasLocalAndLinkedMix: Bool = {
                    let hasLink = presentStates.contains { if case .linked = $0 { return true }; return false }
                    let hasLocal = presentStates.contains { if case .localCopy = $0 { return true }; return false }
                    return hasLink && hasLocal
                }()
                let hasDrift = hasBroken || hasLocalAndLinkedMix || (key.kind == .skills && missingCount > 0 && presentStates.count > 0)

                return AssetComparisonRow(
                    assetName: key.name,
                    kind: key.kind,
                    cellsByToolId: cells,
                    hasDrift: hasDrift
                )
            }

        return AssetComparisonMatrix(columns: columns, rows: rows)
    }
}
