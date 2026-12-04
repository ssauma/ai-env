import Foundation

public struct EditableConfigDocument: Sendable, Equatable {
    public let item: ScannedItem
    public let originalText: String
    public let parsedValue: ConfigValue?

    public init(item: ScannedItem, originalText: String, parsedValue: ConfigValue?) {
        self.item = item
        self.originalText = originalText
        self.parsedValue = parsedValue
    }
}

public struct MCPServerDraft: Sendable, Equatable {
    public var name: String
    public var transport: String
    public var command: String
    public var args: [String]
    public var url: String
    public var env: [String: String]
    public var disabled: Bool

    public init(
        name: String,
        transport: String = "stdio",
        command: String = "",
        args: [String] = [],
        url: String = "",
        env: [String: String] = [:],
        disabled: Bool = false
    ) {
        self.name = name
        self.transport = transport
        self.command = command
        self.args = args
        self.url = url
        self.env = env
        self.disabled = disabled
    }

    public init(from entry: MCPServerEntry) {
        self.name = entry.name
        self.transport = entry.transport
        self.command = entry.command ?? ""
        self.args = entry.args
        self.url = entry.url ?? ""
        self.env = entry.env
        self.disabled = entry.disabled
    }

    public func toConfigObject(targetToolId: String) -> ConfigValue {
        var obj: [String: ConfigValue] = [:]
        if targetToolId == "opencode" {
            if !url.isEmpty {
                obj["type"] = .string("remote")
                obj["url"] = .string(url)
            } else {
                obj["type"] = .string("local")
                var cmdList: [ConfigValue] = []
                if !command.isEmpty { cmdList.append(.string(command)) }
                cmdList.append(contentsOf: args.map(ConfigValue.string))
                obj["command"] = .array(cmdList)
            }
            if !env.isEmpty {
                obj["environment"] = .object(env.mapValues(ConfigValue.string))
            }
            obj["enabled"] = .bool(!disabled)
            return .object(obj)
        }

        if !url.isEmpty {
            if targetToolId == "claude-code" || targetToolId == "vscode-mcp" {
                obj["type"] = .string(transport == "stdio" ? "http" : transport)
            }
            obj["url"] = .string(url)
        } else {
            if !command.isEmpty {
                obj["command"] = .string(command)
            }
            if !args.isEmpty {
                obj["args"] = .array(args.map(ConfigValue.string))
            }
        }
        if !env.isEmpty {
            obj["env"] = .object(env.mapValues(ConfigValue.string))
        }
        if disabled {
            obj["disabled"] = .bool(true)
        }
        return .object(obj)
    }
}

public enum ConfigEditorError: Error, LocalizedError, Sendable {
    case invalidSyntax(String)
    case missingTargetItem(String)
    case readOnlyExtractor(String)
    case unsupportedMCPFormat(ConfigFormat)
    case emptyServerName

    public var errorDescription: String? {
        switch self {
        case let .invalidSyntax(msg):
            return "Cannot save invalid syntax: \(msg)"
        case let .missingTargetItem(id):
            return "Target config item '\(id)' not found."
        case let .readOnlyExtractor(toolName):
            return "MCP configuration for '\(toolName)' is marked read-only."
        case let .unsupportedMCPFormat(fmt):
            return "MCP editing is not supported for format '\(fmt.rawValue)'."
        case .emptyServerName:
            return "MCP server name cannot be empty."
        }
    }
}

public final class ConfigEditorService: Sendable {
    public let defaultEditBackupDirectory: URL

    public init(
        defaultEditBackupDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ai-env/edit-backups", isDirectory: true)
    ) {
        self.defaultEditBackupDirectory = defaultEditBackupDirectory
    }

    public func loadEditableContent(for item: ScannedItem) throws -> EditableConfigDocument {
        let fm = FileManager.default
        if !fm.fileExists(atPath: item.resolvedURL.path) {
            let starter: String
            switch item.rule.format {
            case .json: starter = "{\n}\n"
            default: starter = ""
            }
            let parsed = item.rule.format == .json ? ConfigValue.object([:]) : nil
            return EditableConfigDocument(item: item, originalText: starter, parsedValue: parsed)
        }

        let data = try Data(contentsOf: item.resolvedURL)
        switch item.rule.format {
        case .plist:
            let xml = try PlistCodec.toEditableXMLString(data)
            let parsed = try PlistCodec.parse(data)
            return EditableConfigDocument(item: item, originalText: xml, parsedValue: parsed)

        case .json:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            let parsed = try? JSONCodec.parse(data)
            return EditableConfigDocument(item: item, originalText: text, parsedValue: parsed)

        case .toml:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            let parsed = try? TOMLCodec.parse(text)
            return EditableConfigDocument(item: item, originalText: text, parsedValue: parsed)

        default:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            return EditableConfigDocument(item: item, originalText: text, parsedValue: nil)
        }
    }

    public func validate(text: String, format: ConfigFormat) -> SyntaxValidationResult {
        switch format {
        case .json:
            return JSONCodec.validate(text)
        case .toml:
            return TOMLCodec.validate(text)
        case .plist:
            return PlistCodec.validate(text)
        default:
            return .valid
        }
    }

    public func diff(original: String, modified: String) -> DiffResult {
        LineDiffEngine.diff(original: original, modified: modified)
    }

    public func save(text: String, to item: ScannedItem, editBackupDir: URL? = nil) throws {
        let validation = validate(text: text, format: item.rule.format)
        guard validation.isValid else {
            throw ConfigEditorError.invalidSyntax(validation.message ?? "Unknown syntax error")
        }

        let backupDir = editBackupDir ?? defaultEditBackupDirectory
        try createPreEditBackup(of: item.resolvedURL, toolId: item.toolId, itemId: item.rule.id, backupDir: backupDir)

        let dataToWrite: Data
        if item.rule.format == .plist {
            let value = try PlistCodec.parse(text)
            dataToWrite = try PlistCodec.encodeBinary(value)
        } else {
            guard let utf8 = text.data(using: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            dataToWrite = utf8
        }

        try PathUtilities.atomicWrite(
            data: dataToWrite,
            to: item.resolvedURL,
            plistDomain: item.rule.plistDomain
        )
    }

    // MARK: - MCP Mutations

    public func upsertMCPServer(
        _ draft: MCPServerDraft,
        into tool: ScannedTool,
        extractor: MCPExtractorRule,
        editBackupDir: URL? = nil
    ) throws {
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw ConfigEditorError.emptyServerName }
        guard extractor.writable else { throw ConfigEditorError.readOnlyExtractor(tool.rule.name) }
        guard let item = tool.item(withId: extractor.itemId) else {
            throw ConfigEditorError.missingTargetItem(extractor.itemId)
        }

        let backupDir = editBackupDir ?? defaultEditBackupDirectory
        try createPreEditBackup(of: item.resolvedURL, toolId: tool.id, itemId: item.rule.id, backupDir: backupDir)

        let serverObject = draft.toConfigObject(targetToolId: tool.id)

        switch extractor.format {
        case .json:
            let existing: ConfigValue
            if FileManager.default.fileExists(atPath: item.resolvedURL.path) {
                let data = try Data(contentsOf: item.resolvedURL)
                existing = try JSONCodec.parse(data)
            } else {
                existing = .object([:])
            }
            let fullKeyPath = "\(extractor.keyPath).\(trimmedName)"
            let updated = existing.setting(serverObject, atKeyPath: fullKeyPath)
            let outData = try JSONCodec.encode(updated, prettyPrinted: true)
            try PathUtilities.atomicWrite(data: outData, to: item.resolvedURL)

        case .toml:
            let existingText: String
            if FileManager.default.fileExists(atPath: item.resolvedURL.path) {
                existingText = try String(contentsOf: item.resolvedURL, encoding: .utf8)
            } else {
                existingText = ""
            }
            let tablePath = extractor.keyPath.split(separator: ".").map(String.init) + [trimmedName]
            let values = serverObject.objectValue ?? [:]
            let updatedText = try TOMLSectionEditor.upsertTableSection(
                in: existingText,
                tablePath: tablePath,
                values: values
            )
            guard let outData = updatedText.data(using: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            try PathUtilities.atomicWrite(data: outData, to: item.resolvedURL)

        default:
            throw ConfigEditorError.unsupportedMCPFormat(extractor.format)
        }
    }

    public func deleteMCPServer(
        named serverName: String,
        from tool: ScannedTool,
        extractor: MCPExtractorRule,
        editBackupDir: URL? = nil
    ) throws {
        guard extractor.writable else { throw ConfigEditorError.readOnlyExtractor(tool.rule.name) }
        guard let item = tool.item(withId: extractor.itemId) else {
            throw ConfigEditorError.missingTargetItem(extractor.itemId)
        }
        guard FileManager.default.fileExists(atPath: item.resolvedURL.path) else {
            return
        }

        let backupDir = editBackupDir ?? defaultEditBackupDirectory
        try createPreEditBackup(of: item.resolvedURL, toolId: tool.id, itemId: item.rule.id, backupDir: backupDir)

        switch extractor.format {
        case .json:
            let data = try Data(contentsOf: item.resolvedURL)
            let existing = try JSONCodec.parse(data)
            let pathSegments = extractor.keyPath.split(separator: ".").map(String.init) + [serverName]
            let updated = existing.removing(atPathSegments: pathSegments)
            let outData = try JSONCodec.encode(updated, prettyPrinted: true)
            try PathUtilities.atomicWrite(data: outData, to: item.resolvedURL)

        case .toml:
            let existingText = try String(contentsOf: item.resolvedURL, encoding: .utf8)
            let tablePath = extractor.keyPath.split(separator: ".").map(String.init) + [serverName]
            let updatedText = try TOMLSectionEditor.removeTableSection(in: existingText, tablePath: tablePath)
            guard let outData = updatedText.data(using: .utf8) else {
                throw ConfigCodecError.invalidUTF8
            }
            try PathUtilities.atomicWrite(data: outData, to: item.resolvedURL)

        default:
            throw ConfigEditorError.unsupportedMCPFormat(extractor.format)
        }
    }

    public func copyMCPServer(
        _ source: MCPServerEntry,
        to targetTool: ScannedTool,
        targetExtractor: MCPExtractorRule,
        editBackupDir: URL? = nil
    ) throws {
        let draft = MCPServerDraft(from: source)
        try upsertMCPServer(draft, into: targetTool, extractor: targetExtractor, editBackupDir: editBackupDir)
    }

    private func createPreEditBackup(of url: URL, toolId: String, itemId: String, backupDir: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }

        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        let filename = "\(stamp)-\(toolId)-\(itemId)-\(url.lastPathComponent)"
        let dest = backupDir.appendingPathComponent(filename)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: url, to: dest)
    }
}
