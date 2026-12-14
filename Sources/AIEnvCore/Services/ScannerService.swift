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

                for entry in extracted {
                    if let issueInfo = Self.validateMCPServer(entry, homeDirectory: homeDirectory) {
                        diagnostics.append(DiagnosticIssue(
                            severity: issueInfo.severity,
                            kind: .brokenMCPCommand,
                            toolId: entry.toolId,
                            toolName: entry.toolName,
                            itemId: entry.sourceItemId,
                            mcpServerName: entry.name,
                            scopeLabel: "User",
                            title: "Broken MCP server: \(entry.name)",
                            detail: issueInfo.reason,
                            path: entry.sourcePath
                        ))
                    }
                }

                for item in scannedTool.items where item.exists && item.kindOrFormatSupportsHooks {
                    if let parsed = item.parsedValue {
                        let hookIssues = Self.validateHooks(
                            in: parsed,
                            toolId: scannedTool.id,
                            toolName: scannedTool.rule.name,
                            itemId: item.rule.id,
                            path: item.rule.path,
                            homeDirectory: homeDirectory,
                            scopeLabel: "User",
                            projectPath: nil
                        )
                        diagnostics.append(contentsOf: hookIssues)
                    }
                }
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
                scopeLabel: "User",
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
                let data = try PathUtilities.safeReadData(at: url)
                switch rule.format {
                case .json:
                    parsedValue = try JSONCodec.parse(data, allowJSONC: rule.allowJSONC || tool.category == .ide)
                case .toml:
                    parsedValue = try TOMLCodec.parse(data)
                case .plist:
                    parsedValue = try PlistCodec.parse(data)
                default:
                    break
                }
            } catch let readErr as PathReadError {
                parseError = readErr.localizedDescription
                diagnostics.append(DiagnosticIssue(
                    severity: .warning,
                    kind: .unreadable,
                    toolId: tool.id,
                    toolName: tool.name,
                    itemId: rule.id,
                    scopeLabel: "User",
                    title: "File exceeds read limit: \(rule.label)",
                    detail: readErr.localizedDescription,
                    path: rule.path
                ))
            } catch {
                parseError = error.localizedDescription
                diagnostics.append(DiagnosticIssue(
                    severity: .error,
                    kind: .parseError,
                    toolId: tool.id,
                    toolName: tool.name,
                    itemId: rule.id,
                    scopeLabel: "User",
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
                scopeLabel: "User",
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
                    scopeLabel: "User",
                    assetName: name,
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

            entries.append(contentsOf: Self.extractMCPServers(
                from: serversDict,
                toolId: tool.id,
                toolName: tool.rule.name,
                sourceItemId: item.rule.id,
                sourcePath: item.rule.path
            ))
        }
        return entries
    }

    public static func extractMCPServers(
        from serversDict: [String: ConfigValue],
        toolId: String,
        toolName: String,
        sourceItemId: String,
        sourcePath: String
    ) -> [MCPServerEntry] {
        var entries: [MCPServerEntry] = []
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
                toolId: toolId,
                toolName: toolName,
                sourceItemId: sourceItemId,
                sourcePath: sourcePath,
                transport: transport,
                command: command,
                args: args,
                url: url,
                env: envDict,
                disabled: disabled,
                rawConfig: serverConfig
            ))
        }
        return entries
    }

    // MARK: - MCP & Hook Health Validation

    public static func validateMCPServer(
        _ entry: MCPServerEntry,
        homeDirectory: URL,
        projectDirectory: URL? = nil
    ) -> (severity: DiagnosticSeverity, reason: String)? {
        if entry.disabled {
            return nil
        }

        if let rawURL = entry.url {
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: trimmed),
                  let scheme = parsed.scheme?.lowercased(),
                  ["http", "https", "ws", "wss"].contains(scheme),
                  let host = parsed.host,
                  !host.isEmpty else {
                return (.warning, "Invalid MCP endpoint URL '\(rawURL)'.")
            }
            return nil
        }

        guard let rawCmd = entry.command?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCmd.isEmpty else {
            return (.error, "No command or URL configured for stdio MCP server.")
        }

        // Ignore commands containing shell/env placeholders like ${...}
        if rawCmd.contains("${") || rawCmd.hasPrefix("$") {
            return nil
        }

        let fm = FileManager.default
        if rawCmd.contains("/") || rawCmd.hasPrefix("~") || rawCmd.hasPrefix(".") {
            let resolvedURL: URL
            if rawCmd.hasPrefix("~/") || rawCmd == "~" {
                resolvedURL = PathUtilities.expandTilde(rawCmd, homeDirectory: homeDirectory)
            } else if rawCmd.hasPrefix("/") {
                resolvedURL = URL(fileURLWithPath: rawCmd)
            } else {
                let base = projectDirectory ?? homeDirectory
                resolvedURL = base.appendingPathComponent(rawCmd).standardizedFileURL
            }

            if !fm.fileExists(atPath: resolvedURL.path) {
                let extra = rawCmd.hasPrefix("./") && projectDirectory == nil
                    ? " (relative command path depends on working directory and may fail across tools)"
                    : ""
                return (.error, "Executable '\(rawCmd)' does not exist on disk\(extra).")
            }
        } else {
            if !executableExistsInSearchPaths(rawCmd, homeDirectory: homeDirectory) {
                return (.warning, "Command '\(rawCmd)' was not found in PATH or Homebrew bin directories.")
            }
        }

        for arg in entry.args {
            let trimmedArg = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedArg.isEmpty else { continue }
            if trimmedArg.contains("://") || trimmedArg.contains("${") || trimmedArg.contains("*") || trimmedArg.hasPrefix("$") || trimmedArg.hasPrefix("-") {
                continue
            }
            if trimmedArg.hasPrefix("~/") || (trimmedArg.hasPrefix("/") && !trimmedArg.hasPrefix("//")) {
                let expanded = PathUtilities.expandTilde(trimmedArg, homeDirectory: homeDirectory)
                if !fm.fileExists(atPath: expanded.path) {
                    return (.error, "Referenced path argument '\(trimmedArg)' does not exist.")
                }
            }
        }

        return nil
    }

    public static func validateHooks(
        in parsed: ConfigValue,
        toolId: String,
        toolName: String,
        itemId: String,
        path: String,
        homeDirectory: URL,
        scopeLabel: String,
        projectPath: String? = nil
    ) -> [DiagnosticIssue] {
        guard let hooksVal = parsed.value(atKeyPath: "hooks")
            ?? ((itemId == "hooks-json" || itemId.hasSuffix("hooks.json")) ? parsed : nil) else {
            return []
        }

        var commands: [String] = []
        collectHookCommands(from: hooksVal, into: &commands)

        let fm = FileManager.default
        var seenMissing: Set<String> = []
        var issues: [DiagnosticIssue] = []

        for cmd in commands {
            for rawToken in cmd.split(whereSeparator: \.isWhitespace).map(String.init) {
                let clean = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,;"))
                guard clean.hasPrefix("/") || clean.hasPrefix("~/") else { continue }
                if clean.hasPrefix("//") || clean.contains("$") || clean.contains("*") || clean.contains("://") {
                    continue
                }
                // Ignore /dev/* or common shell redirections
                if clean.hasPrefix("/dev/") || clean.hasPrefix("/tmp/") { continue }

                let expanded = PathUtilities.expandTilde(clean, homeDirectory: homeDirectory)
                if !fm.fileExists(atPath: expanded.path) && !seenMissing.contains(clean) {
                    seenMissing.insert(clean)
                    issues.append(DiagnosticIssue(
                        severity: .warning,
                        kind: .brokenHookCommand,
                        toolId: toolId,
                        toolName: toolName,
                        itemId: itemId,
                        scopeLabel: scopeLabel,
                        projectPath: projectPath,
                        title: "Hook references missing path",
                        detail: "Hook command references missing file '\(clean)'.",
                        path: path
                    ))
                }
            }
        }

        return issues
    }

    private static func collectHookCommands(from value: ConfigValue, into commands: inout [String]) {
        switch value {
        case let .object(dict):
            if let cmd = dict["command"]?.stringValue, !cmd.isEmpty {
                commands.append(cmd)
            }
            for (_, v) in dict {
                collectHookCommands(from: v, into: &commands)
            }
        case let .array(arr):
            for elem in arr {
                collectHookCommands(from: elem, into: &commands)
            }
        default:
            break
        }
    }

    private static func executableExistsInSearchPaths(_ name: String, homeDirectory: URL) -> Bool {
        let fm = FileManager.default
        let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let extra = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".cargo/bin").path,
            homeDirectory.appendingPathComponent(".bun/bin").path,
            homeDirectory.appendingPathComponent(".nvm/current/bin").path,
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var seen: Set<String> = []
        for dir in (envPaths + extra) where !dir.isEmpty {
            if !seen.insert(dir).inserted { continue }
            let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return true
            }
        }
        return false
    }
}

private extension ScannedItem {
    var kindOrFormatSupportsHooks: Bool {
        (rule.kind == .settings || rule.kind == .hooks) && rule.format == .json
    }
}
