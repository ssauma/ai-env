import Foundation

public final class ScannerService: Sendable {
    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public func scan(ruleset: EffectiveRuleset) -> ScanResult {
        var scannedTools: [ScannedTool] = []
        var allMCPServers: [MCPServerEntry] = []
        var diagnostics: [DiagnosticIssue] = []

        for tool in ruleset.tools where tool.enabled {
            let detectedPaths = tool.detectPaths.filter { rawPath in
                let url = PathUtilities.expandTilde(rawPath, homeDirectory: homeDirectory)
                return PathUtilities.entryExists(at: url)
            }

            var scannedItems: [ScannedItem] = []
            for itemRule in tool.items {
                let scannedItem = scanItem(itemRule, tool: tool, diagnostics: &diagnostics)
                scannedItems.append(scannedItem)
            }

            let isInstalled = !detectedPaths.isEmpty || scannedItems.contains(where: \.exists)
            let scannedTool = ScannedTool(
                rule: tool,
                isInstalled: isInstalled,
                detectedPaths: detectedPaths,
                items: scannedItems
            )
            scannedTools.append(scannedTool)

            if isInstalled {
                let extracted = extractMCPServers(for: scannedTool)
                allMCPServers.append(contentsOf: extracted)
            }
        }

        // Cross-provider MCP drift diagnostics
        let mcpByName = Dictionary(grouping: allMCPServers, by: \.name)
        for (name, entries) in mcpByName where entries.count > 1 {
            let signatures = Set(entries.map(\.comparisonSignature))
            if signatures.count > 1 {
                let toolNames = entries.map(\.toolName).sorted().joined(separator: ", ")
                diagnostics.append(DiagnosticIssue(
                    severity: .info,
                    kind: .mcpDrift,
                    toolId: entries[0].toolId,
                    toolName: "Cross-Provider MCP",
                    mcpServerName: name,
                    title: "MCP config drift: \(name)",
                    detail: "Server '\(name)' differs across \(toolNames)."
                ))
            }
        }

        return ScanResult(
            scannedAt: Date(),
            rulesetVersion: ruleset.activeVersion,
            tools: scannedTools,
            mcpServers: allMCPServers.sorted {
                if $0.name.lowercased() == $1.name.lowercased() {
                    return $0.toolName < $1.toolName
                }
                return $0.name.lowercased() < $1.name.lowercased()
            },
            diagnostics: diagnostics
        )
    }

    private func scanItem(
        _ rule: ConfigItemRule,
        tool: ToolRule,
        diagnostics: inout [DiagnosticIssue]
    ) -> ScannedItem {
        let fm = FileManager.default
        let url = PathUtilities.expandTilde(rule.path, homeDirectory: homeDirectory)
        let symlinkInfo = PathUtilities.inspectSymlink(at: url)
        let exists = PathUtilities.entryExists(at: url)

        if symlinkInfo.isSymlink && symlinkInfo.isBroken {
            diagnostics.append(DiagnosticIssue(
                severity: .warning,
                kind: .brokenSymlink,
                toolId: tool.id,
                toolName: tool.name,
                itemId: rule.id,
                symlinkTarget: symlinkInfo.target,
                title: "Broken symlink: \(rule.label)",
                detail: "Target '\(symlinkInfo.target ?? "unknown")' does not exist.",
                path: rule.path
            ))
            return ScannedItem(
                toolId: tool.id,
                rule: rule,
                resolvedURL: url,
                exists: true,
                isDirectory: false,
                size: 0,
                modifiedAt: nil,
                symlinkInfo: symlinkInfo,
                parsedValue: nil,
                parseError: "Broken symlink -> \(symlinkInfo.target ?? "unknown")",
                children: []
            )
        }

        guard exists else {
            return ScannedItem(
                toolId: tool.id,
                rule: rule,
                resolvedURL: url,
                exists: false,
                isDirectory: rule.format == .directory,
                size: 0,
                modifiedAt: nil,
                symlinkInfo: symlinkInfo,
                parsedValue: nil,
                parseError: nil,
                children: []
            )
        }

        let isDir = PathUtilities.isDirectory(at: url)
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let modDate = attrs?[.modificationDate] as? Date
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if isDir || rule.format == .directory {
            let children = listDirectoryChildren(
                at: url,
                excludePatterns: rule.excludePatterns,
                tool: tool,
                itemPath: rule.path,
                diagnostics: &diagnostics
            )
            return ScannedItem(
                toolId: tool.id,
                rule: rule,
                resolvedURL: url,
                exists: true,
                isDirectory: true,
                size: fileSize,
                modifiedAt: modDate,
                symlinkInfo: symlinkInfo,
                parsedValue: nil,
                parseError: nil,
                children: children
            )
        }

        // Regular file (or symlink to regular file)
        var parsedValue: ConfigValue?
        var parseError: String?

        if rule.format.isStructuredText {
            do {
                let data = try Data(contentsOf: url)
                switch rule.format {
                case .json:
                    parsedValue = try JSONCodec.parse(data, allowJSONC: tool.category == .ide)
                case .toml:
                    parsedValue = try TOMLCodec.parse(data)
                case .plist:
                    parsedValue = try PlistCodec.parse(data)
                default:
                    break
                }
            } catch {
                parseError = error.localizedDescription
                diagnostics.append(DiagnosticIssue(
                    severity: .error,
                    kind: .parseError,
                    toolId: tool.id,
                    toolName: tool.name,
                    itemId: rule.id,
                    title: "Parse error in \(rule.label)",
                    detail: error.localizedDescription,
                    path: rule.path
                ))
            }
        } else if !fm.isReadableFile(atPath: url.path) {
            parseError = "File is not readable (check macOS permissions)"
            diagnostics.append(DiagnosticIssue(
                severity: .warning,
                kind: .unreadable,
                toolId: tool.id,
                toolName: tool.name,
                itemId: rule.id,
                title: "Unreadable file: \(rule.label)",
                detail: "macOS denied read access to \(rule.path).",
                path: rule.path
            ))
        }

        return ScannedItem(
            toolId: tool.id,
            rule: rule,
            resolvedURL: url,
            exists: true,
            isDirectory: false,
            size: fileSize,
            modifiedAt: modDate,
            symlinkInfo: symlinkInfo,
            parsedValue: parsedValue,
            parseError: parseError,
            children: []
        )
    }

    private func listDirectoryChildren(
        at dirURL: URL,
        excludePatterns: [String],
        tool: ToolRule,
        itemPath: String,
        diagnostics: inout [DiagnosticIssue]
    ) -> [DirectoryChildEntry] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var entries: [DirectoryChildEntry] = []
        for childURL in contents.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
            let name = childURL.lastPathComponent
            if name == ".DS_Store" { continue }
            if PathUtilities.matchesAnyPattern(name, patterns: excludePatterns) { continue }

            let symlink = PathUtilities.inspectSymlink(at: childURL)
            if symlink.isSymlink && symlink.isBroken {
                diagnostics.append(DiagnosticIssue(
                    severity: .warning,
                    kind: .brokenSymlink,
                    toolId: tool.id,
                    toolName: tool.name,
                    symlinkTarget: symlink.target,
                    title: "Broken symlink in \(itemPath)",
                    detail: "\(name) -> \(symlink.target ?? "unknown")",
                    path: "\(itemPath)/\(name)"
                ))
            }

            let isDir = symlink.isBroken ? false : PathUtilities.isDirectory(at: childURL)
            let attrs = try? fm.attributesOfItem(atPath: childURL.path)
            let modDate = attrs?[.modificationDate] as? Date
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

            entries.append(DirectoryChildEntry(
                name: name,
                relativePath: name,
                resolvedURL: childURL,
                isDirectory: isDir,
                size: size,
                modifiedAt: modDate,
                symlinkInfo: symlink
            ))
        }
        return entries
    }

    private func extractMCPServers(for tool: ScannedTool) -> [MCPServerEntry] {
        var entries: [MCPServerEntry] = []
        for extractor in tool.rule.mcpExtractors {
            guard let item = tool.item(withId: extractor.itemId),
                  let rootVal = item.parsedValue,
                  let serversDict = rootVal.value(atKeyPath: extractor.keyPath)?.objectValue else {
                continue
            }

            for serverName in serversDict.keys.sorted() {
                guard let serverConfig = serversDict[serverName],
                      let dict = serverConfig.objectValue else {
                    continue
                }

                // Support standard command: String or OpenCode-style command: [String]
                var command = dict["command"]?.stringValue
                var args = dict["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
                if command == nil, let cmdArray = dict["command"]?.arrayValue?.compactMap(\.stringValue), let first = cmdArray.first {
                    command = first
                    args = Array(cmdArray.dropFirst())
                }

                let url = dict["url"]?.stringValue
                    ?? dict["httpUrl"]?.stringValue
                    ?? dict["serverUrl"]?.stringValue

                let transport: String
                if let explicit = dict["type"]?.stringValue ?? dict["transport"]?.stringValue {
                    transport = explicit
                } else if url != nil {
                    transport = "http"
                } else {
                    transport = "stdio"
                }

                let envDict = (dict["env"]?.objectValue ?? dict["environment"]?.objectValue ?? [:])
                    .compactMapValues(\.displayString)

                let disabled = (dict["disabled"]?.boolValue == true)
                    || (dict["enabled"]?.boolValue == false)

                entries.append(MCPServerEntry(
                    name: serverName,
                    toolId: tool.id,
                    toolName: tool.rule.name,
                    sourceItemId: item.rule.id,
                    sourcePath: item.rule.path,
                    transport: transport,
                    command: command,
                    args: args,
                    url: url,
                    env: envDict,
                    disabled: disabled,
                    rawConfig: serverConfig
                ))
            }
        }
        return entries
    }
}
