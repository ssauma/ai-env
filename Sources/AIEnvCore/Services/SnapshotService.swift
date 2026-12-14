import CryptoKit
import Foundation

public enum SecretMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case full
    case redacted

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: return "Full (Local Restore)"
        case .redacted: return "Redacted (Share / Export)"
        }
    }

    public var summary: String {
        switch self {
        case .full:
            return "Includes all selected files and credentials verbatim (0700 permissions)."
        case .redacted:
            return "Excludes auth files and masks API keys, tokens, and secrets with <REDACTED>."
        }
    }
}

public enum SnapshotEntryKind: String, Codable, Sendable {
    case file
    case symlink
}

public struct SnapshotEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let toolId: String
    public let toolName: String
    public let itemId: String
    public let originalPath: String
    public let payloadRelativePath: String?
    public let entryKind: SnapshotEntryKind
    public let symlinkTarget: String?
    public let sha256: String?
    public let size: Int64
    public let format: ConfigFormat
    public let plistDomain: String?
    public let redactedKeyPaths: [String]

    public init(
        id: String,
        toolId: String,
        toolName: String,
        itemId: String,
        originalPath: String,
        payloadRelativePath: String?,
        entryKind: SnapshotEntryKind,
        symlinkTarget: String?,
        sha256: String?,
        size: Int64,
        format: ConfigFormat,
        plistDomain: String?,
        redactedKeyPaths: [String]
    ) {
        self.id = id
        self.toolId = toolId
        self.toolName = toolName
        self.itemId = itemId
        self.originalPath = originalPath
        self.payloadRelativePath = payloadRelativePath
        self.entryKind = entryKind
        self.symlinkTarget = symlinkTarget
        self.sha256 = sha256
        self.size = size
        self.format = format
        self.plistDomain = plistDomain
        self.redactedKeyPaths = redactedKeyPaths
    }
}

public struct SnapshotManifest: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let id: String
    public let createdAt: Date
    public let label: String
    public let secretMode: SecretMode
    public let rulesetVersion: String
    public let hostname: String
    public let entries: [SnapshotEntry]
    public let warnings: [String]

    public init(
        formatVersion: Int = SnapshotManifest.currentFormatVersion,
        id: String,
        createdAt: Date,
        label: String,
        secretMode: SecretMode,
        rulesetVersion: String,
        hostname: String,
        entries: [SnapshotEntry],
        warnings: [String] = []
    ) {
        self.formatVersion = formatVersion
        self.id = id
        self.createdAt = createdAt
        self.label = label
        self.secretMode = secretMode
        self.rulesetVersion = rulesetVersion
        self.hostname = hostname
        self.entries = entries
        self.warnings = warnings
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, id, createdAt, label, secretMode, rulesetVersion, hostname, entries, warnings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        id = try c.decode(String.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        label = try c.decode(String.self, forKey: .label)
        secretMode = try c.decode(SecretMode.self, forKey: .secretMode)
        rulesetVersion = try c.decode(String.self, forKey: .rulesetVersion)
        hostname = try c.decode(String.self, forKey: .hostname)
        entries = try c.decode([SnapshotEntry].self, forKey: .entries)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}

public struct SnapshotRecord: Identifiable, Sendable, Equatable {
    public var id: String { manifest.id }
    public let manifest: SnapshotManifest
    public let directoryURL: URL
    public let totalBytes: Int64

    public init(manifest: SnapshotManifest, directoryURL: URL, totalBytes: Int64) {
        self.manifest = manifest
        self.directoryURL = directoryURL
        self.totalBytes = totalBytes
    }
}

public struct SnapshotVerificationResult: Sendable, Equatable {
    public let isValid: Bool
    public let checkedFiles: Int
    public let missingPayloadPaths: [String]
    public let mismatchedChecksums: [String]

    public init(
        isValid: Bool,
        checkedFiles: Int,
        missingPayloadPaths: [String],
        mismatchedChecksums: [String]
    ) {
        self.isValid = isValid
        self.checkedFiles = checkedFiles
        self.missingPayloadPaths = missingPayloadPaths
        self.mismatchedChecksums = mismatchedChecksums
    }
}

public enum SnapshotDiffStatus: String, Sendable, Equatable {
    case unchanged
    case modified
    case missingLocally
    case symlinkChanged
}

public struct SnapshotEntryDiff: Identifiable, Sendable, Equatable {
    public var id: String { entry.id }
    public let entry: SnapshotEntry
    public let status: SnapshotDiffStatus
    public let diffResult: DiffResult?

    public init(entry: SnapshotEntry, status: SnapshotDiffStatus, diffResult: DiffResult?) {
        self.entry = entry
        self.status = status
        self.diffResult = diffResult
    }
}

public struct RestoreFailure: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.id = path
        self.path = path
        self.reason = reason
    }
}

public struct RestoreReport: Sendable, Equatable {
    public let safetySnapshotId: String
    public let safetySnapshotLabel: String
    public let restoredCount: Int
    public let skippedCount: Int
    public let failures: [RestoreFailure]

    public init(
        safetySnapshotId: String,
        safetySnapshotLabel: String,
        restoredCount: Int,
        skippedCount: Int,
        failures: [RestoreFailure]
    ) {
        self.safetySnapshotId = safetySnapshotId
        self.safetySnapshotLabel = safetySnapshotLabel
        self.restoredCount = restoredCount
        self.skippedCount = skippedCount
        self.failures = failures
    }
}

public enum SnapshotError: Error, LocalizedError, Sendable {
    case verificationFailed(missing: Int, mismatched: Int)
    case nothingSelected

    public var errorDescription: String? {
        switch self {
        case let .verificationFailed(missing, mismatched):
            return "Snapshot integrity check failed (\(missing) missing files, \(mismatched) checksum mismatches)."
        case .nothingSelected:
            return "No snapshot entries selected for restore."
        }
    }
}

public final class SnapshotService: Sendable {
    public typealias ManifestWriter = @Sendable (Data, URL) throws -> Void

    public let homeDirectory: URL
    private let manifestWriter: ManifestWriter?

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        manifestWriter: ManifestWriter? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.manifestWriter = manifestWriter
    }

    public static var defaultBackupRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ai-env/backups", isDirectory: true)
    }

    // MARK: - Create Snapshot

    @discardableResult
    public func createSnapshot(
        label: String,
        secretMode: SecretMode,
        toolIds: Set<String>? = nil,
        includeNonDefaultItems: Bool = false,
        scanResult: ScanResult,
        backupRoot: URL
    ) throws -> SnapshotRecord {
        let fm = FileManager.default
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)

        let now = Date()
        let stamp = timestampString(from: now)
        let shortId = String(UUID().uuidString.prefix(8)).lowercased()
        let folderName = "\(stamp)-\(shortId)"
        let snapshotDir = backupRoot.appendingPathComponent(folderName, isDirectory: true)
        let payloadDir = snapshotDir.appendingPathComponent("payload", isDirectory: true)

        try fm.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        var didCommit = false
        defer {
            if !didCommit {
                try? fm.removeItem(at: snapshotDir)
            }
        }
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: snapshotDir.path)

        var entries: [SnapshotEntry] = []
        var warnings: [String] = []
        var totalBytes: Int64 = 0

        let targetTools = scanResult.tools.filter { tool in
            guard tool.isInstalled else { return false }
            if let toolIds { return toolIds.contains(tool.id) }
            return true
        }

        for tool in targetTools {
            for item in tool.items where item.exists {
                if !includeNonDefaultItems && !item.rule.backupByDefault {
                    continue
                }
                if secretMode == .redacted && tool.rule.secretRules.sensitiveFileKinds.contains(item.rule.kind) {
                    continue
                }

                collectEntries(
                    at: item.resolvedURL,
                    tool: tool,
                    itemRule: item.rule,
                    secretMode: secretMode,
                    payloadDir: payloadDir,
                    entries: &entries,
                    warnings: &warnings,
                    totalBytes: &totalBytes
                )
            }
        }

        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmedLabel.isEmpty ? "Snapshot \(stamp)" : trimmedLabel

        let manifest = SnapshotManifest(
            id: folderName,
            createdAt: now,
            label: finalLabel,
            secretMode: secretMode,
            rulesetVersion: scanResult.rulesetVersion,
            hostname: ProcessInfo.processInfo.hostName,
            entries: entries,
            warnings: warnings
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        try writeManifestData(manifestData, to: snapshotDir.appendingPathComponent("manifest.json"))
        didCommit = true

        return SnapshotRecord(manifest: manifest, directoryURL: snapshotDir, totalBytes: totalBytes)
    }

    private func writeManifestData(_ data: Data, to url: URL) throws {
        if let manifestWriter {
            try manifestWriter(data, url)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    // MARK: - List & Delete

    public func listSnapshots(in backupRoot: URL) -> [SnapshotRecord] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: backupRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var records: [SnapshotRecord] = []
        for dir in dirs where PathUtilities.isDirectory(at: dir) {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? PathUtilities.safeReadData(at: manifestURL),
                  let manifest = try? decoder.decode(SnapshotManifest.self, from: data) else {
                continue
            }
            let totalBytes = manifest.entries.reduce(Int64(0)) { $0 + $1.size }
            records.append(SnapshotRecord(manifest: manifest, directoryURL: dir, totalBytes: totalBytes))
        }
        return records.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    public func deleteSnapshot(_ record: SnapshotRecord) throws {
        try FileManager.default.removeItem(at: record.directoryURL)
    }

    // MARK: - Verify & Diff

    public func verifySnapshot(_ record: SnapshotRecord) -> SnapshotVerificationResult {
        let fm = FileManager.default
        let payloadDir = record.directoryURL.appendingPathComponent("payload", isDirectory: true)
        var checked = 0
        var missing: [String] = []
        var mismatched: [String] = []

        for entry in record.manifest.entries where entry.entryKind == .file {
            guard let rel = entry.payloadRelativePath else { continue }
            let fileURL = payloadDir.appendingPathComponent(rel)
            checked += 1
            guard fm.fileExists(atPath: fileURL.path) else {
                missing.append(rel)
                continue
            }
            if let expected = entry.sha256,
               let data = try? PathUtilities.safeReadData(at: fileURL) {
                let actual = sha256Hex(data)
                if actual != expected {
                    mismatched.append(rel)
                }
            }
        }

        return SnapshotVerificationResult(
            isValid: missing.isEmpty && mismatched.isEmpty,
            checkedFiles: checked,
            missingPayloadPaths: missing,
            mismatchedChecksums: mismatched
        )
    }

    public func diffSnapshot(_ record: SnapshotRecord) -> [SnapshotEntryDiff] {
        let fm = FileManager.default
        let payloadDir = record.directoryURL.appendingPathComponent("payload", isDirectory: true)

        return record.manifest.entries.map { entry in
            let localURL = PathUtilities.expandTilde(entry.originalPath, homeDirectory: homeDirectory)

            if entry.entryKind == .symlink {
                let localSym = PathUtilities.inspectSymlink(at: localURL)
                if !PathUtilities.entryExists(at: localURL) {
                    return SnapshotEntryDiff(entry: entry, status: .missingLocally, diffResult: nil)
                }
                if localSym.isSymlink && localSym.target == entry.symlinkTarget {
                    return SnapshotEntryDiff(entry: entry, status: .unchanged, diffResult: nil)
                }
                let oldText = localSym.isSymlink ? "symlink -> \(localSym.target ?? "")\n" : "regular file/dir\n"
                let newText = "symlink -> \(entry.symlinkTarget ?? "")\n"
                return SnapshotEntryDiff(
                    entry: entry,
                    status: .symlinkChanged,
                    diffResult: LineDiffEngine.diff(original: oldText, modified: newText)
                )
            }

            guard let rel = entry.payloadRelativePath,
                  let snapData = try? PathUtilities.safeReadData(at: payloadDir.appendingPathComponent(rel)) else {
                return SnapshotEntryDiff(entry: entry, status: .modified, diffResult: nil)
            }

            guard fm.fileExists(atPath: localURL.path),
                  let localData = try? PathUtilities.safeReadData(at: localURL) else {
                let snapText = readableText(for: snapData, format: entry.format) ?? "<binary \(snapData.count) bytes>"
                return SnapshotEntryDiff(
                    entry: entry,
                    status: .missingLocally,
                    diffResult: LineDiffEngine.diff(original: "", modified: snapText)
                )
            }

            let effectiveLocalData: Data
            if record.manifest.secretMode == .redacted {
                let (redactedLocal, _) = redactIfStructured(
                    data: localData,
                    format: entry.format,
                    extraPatterns: entry.redactedKeyPaths
                )
                effectiveLocalData = redactedLocal
            } else {
                effectiveLocalData = localData
            }

            if sha256Hex(effectiveLocalData) == entry.sha256 {
                return SnapshotEntryDiff(entry: entry, status: .unchanged, diffResult: nil)
            }

            if var localText = readableText(for: effectiveLocalData, format: entry.format),
               let snapText = readableText(for: snapData, format: entry.format) {
                if record.manifest.secretMode == .redacted {
                    localText = SecretRedactor.redactInlineSecrets(localText)
                }
                let diff = LineDiffEngine.diff(original: localText, modified: snapText)
                let status: SnapshotDiffStatus = diff.hasChanges ? .modified : .unchanged
                return SnapshotEntryDiff(entry: entry, status: status, diffResult: diff)
            }

            return SnapshotEntryDiff(entry: entry, status: .modified, diffResult: nil)
        }
    }

    // MARK: - Restore

    public func restoreSnapshot(
        _ record: SnapshotRecord,
        selectedEntryIds: Set<String>,
        preserveLocalSecrets: Bool = true,
        backupRoot: URL,
        currentScan: ScanResult
    ) throws -> RestoreReport {
        let selected = record.manifest.entries.filter { selectedEntryIds.contains($0.id) }
        guard !selected.isEmpty else {
            throw SnapshotError.nothingSelected
        }

        let verification = verifySnapshot(record)
        guard verification.isValid else {
            throw SnapshotError.verificationFailed(
                missing: verification.missingPayloadPaths.count,
                mismatched: verification.mismatchedChecksums.count
            )
        }

        // Automatic safety snapshot of current state before mutating anything
        let safetyLabel = "pre-restore-\(timestampString(from: Date()))"
        let affectedToolIds = Set(selected.map(\.toolId))
        let safetySnapshot = try createSnapshot(
            label: safetyLabel,
            secretMode: .full,
            toolIds: affectedToolIds,
            includeNonDefaultItems: true,
            scanResult: currentScan,
            backupRoot: backupRoot
        )

        let fm = FileManager.default
        let payloadDir = record.directoryURL.appendingPathComponent("payload", isDirectory: true)
        var restoredCount = 0
        var skippedCount = 0
        var failures: [RestoreFailure] = []

        for entry in selected {
            let destURL = PathUtilities.expandTilde(entry.originalPath, homeDirectory: homeDirectory)

            do {
                if entry.entryKind == .symlink {
                    guard let target = entry.symlinkTarget else {
                        skippedCount += 1
                        continue
                    }
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if PathUtilities.entryExists(at: destURL) {
                        try fm.removeItem(at: destURL)
                    }
                    try fm.createSymbolicLink(atPath: destURL.path, withDestinationPath: target)
                    restoredCount += 1
                    continue
                }

                guard let rel = entry.payloadRelativePath else {
                    skippedCount += 1
                    continue
                }
                let srcURL = payloadDir.appendingPathComponent(rel)
                var dataToWrite = try PathUtilities.safeReadData(at: srcURL)

                let shouldMergeSecrets = preserveLocalSecrets
                    && (record.manifest.secretMode == .redacted || !entry.redactedKeyPaths.isEmpty)
                if shouldMergeSecrets, fm.fileExists(atPath: destURL.path),
                   let localData = try? PathUtilities.safeReadData(at: destURL) {
                    dataToWrite = mergeSecretsIfStructured(
                        incomingData: dataToWrite,
                        existingLocalData: localData,
                        format: entry.format
                    )
                }

                // If destination is currently a symlink, remove it first so atomicWrite creates a real file
                if PathUtilities.inspectSymlink(at: destURL).isSymlink {
                    try fm.removeItem(at: destURL)
                }

                try PathUtilities.atomicWrite(data: dataToWrite, to: destURL, plistDomain: entry.plistDomain)
                restoredCount += 1
            } catch {
                failures.append(RestoreFailure(path: entry.originalPath, reason: error.localizedDescription))
            }
        }

        return RestoreReport(
            safetySnapshotId: safetySnapshot.id,
            safetySnapshotLabel: safetySnapshot.manifest.label,
            restoredCount: restoredCount,
            skippedCount: skippedCount,
            failures: failures
        )
    }

    // MARK: - Private Collection & Helpers

    private func collectEntries(
        at url: URL,
        tool: ScannedTool,
        itemRule: ConfigItemRule,
        secretMode: SecretMode,
        payloadDir: URL,
        entries: inout [SnapshotEntry],
        warnings: inout [String],
        totalBytes: inout Int64
    ) {
        let fm = FileManager.default
        let symlink = PathUtilities.inspectSymlink(at: url)
        let contractedPath = PathUtilities.contractTilde(url, homeDirectory: homeDirectory)

        if symlink.isSymlink {
            entries.append(SnapshotEntry(
                id: "\(tool.id)::\(itemRule.id)::\(contractedPath)",
                toolId: tool.id,
                toolName: tool.rule.name,
                itemId: itemRule.id,
                originalPath: contractedPath,
                payloadRelativePath: nil,
                entryKind: .symlink,
                symlinkTarget: symlink.target,
                sha256: nil,
                size: 0,
                format: itemRule.format,
                plistDomain: itemRule.plistDomain,
                redactedKeyPaths: []
            ))
            return
        }

        if PathUtilities.isDirectory(at: url) {
            guard let children = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: []
            ) else {
                return
            }

            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                if name == ".DS_Store" { continue }
                if PathUtilities.matchesAnyPattern(name, patterns: itemRule.excludePatterns) { continue }
                if secretMode == .redacted && isSensitiveFilename(name) { continue }

                collectEntries(
                    at: child,
                    tool: tool,
                    itemRule: itemRule,
                    secretMode: secretMode,
                    payloadDir: payloadDir,
                    entries: &entries,
                    warnings: &warnings,
                    totalBytes: &totalBytes
                )
            }
            return
        }

        // Regular file
        guard fm.fileExists(atPath: url.path) else { return }
        if secretMode == .redacted && isSensitiveFilename(url.lastPathComponent) { return }

        var fileData: Data
        do {
            fileData = try PathUtilities.safeReadData(at: url)
        } catch let readError as PathReadError {
            warnings.append("Skipped oversized file '\(contractedPath)': \(readError.localizedDescription)")
            return
        } catch {
            warnings.append("Skipped unreadable file '\(contractedPath)': \(error.localizedDescription)")
            return
        }

        var redactedKeys: [String] = []
        let inferredFormat = inferFormat(for: url, fallback: itemRule.format)

        if secretMode == .redacted {
            let (redactedData, keys) = redactIfStructured(
                data: fileData,
                format: inferredFormat,
                extraPatterns: tool.rule.secretRules.sensitiveKeyPatterns
            )
            fileData = redactedData
            redactedKeys = keys
        }

        let relPath = makePayloadRelativePath(contractedPath: contractedPath, toolId: tool.id)
        let destPayloadURL = payloadDir.appendingPathComponent(relPath)
        do {
            try fm.createDirectory(at: destPayloadURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileData.write(to: destPayloadURL, options: .atomic)
        } catch {
            return
        }

        let digest = sha256Hex(fileData)
        let size = Int64(fileData.count)
        totalBytes += size

        entries.append(SnapshotEntry(
            id: "\(tool.id)::\(itemRule.id)::\(contractedPath)",
            toolId: tool.id,
            toolName: tool.rule.name,
            itemId: itemRule.id,
            originalPath: contractedPath,
            payloadRelativePath: relPath,
            entryKind: .file,
            symlinkTarget: nil,
            sha256: digest,
            size: size,
            format: inferredFormat,
            plistDomain: itemRule.plistDomain,
            redactedKeyPaths: redactedKeys
        ))
    }

    private func makePayloadRelativePath(contractedPath: String, toolId: String) -> String {
        if contractedPath.hasPrefix("~/") {
            return "home/" + String(contractedPath.dropFirst(2))
        }
        let cleaned = contractedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "abs/\(toolId)/\(cleaned)"
    }

    private func inferFormat(for url: URL, fallback: ConfigFormat) -> ConfigFormat {
        if fallback != .directory { return fallback }
        switch url.pathExtension.lowercased() {
        case "json": return .json
        case "toml": return .toml
        case "plist": return .plist
        case "yml", "yaml": return .yaml
        case "md", "markdown": return .markdown
        default: return .text
        }
    }

    private func isSensitiveFilename(_ name: String) -> Bool {
        PathUtilities.matchesAnyPattern(
            name,
            patterns: ["*auth*.json", "*credential*", "*.key", "*.pem", "*secret*"]
        )
    }

    private func redactIfStructured(
        data: Data,
        format: ConfigFormat,
        extraPatterns: [String]
    ) -> (Data, [String]) {
        switch format {
        case .json:
            let parsed = (try? JSONCodec.parse(data, allowJSONC: false))
                ?? (try? JSONCodec.parse(data, allowJSONC: true))
            if let value = parsed {
                let (redacted, paths) = SecretRedactor.redact(value, extraKeyPatterns: extraPatterns)
                if let encoded = try? JSONCodec.encode(redacted, prettyPrinted: true) {
                    return (encoded, paths)
                }
            }
        case .toml:
            if let text = String(data: data, encoding: .utf8),
               let value = try? TOMLCodec.parse(text) {
                let (redacted, paths) = SecretRedactor.redact(value, extraKeyPatterns: extraPatterns)
                let encoded = TOMLCodec.encode(redacted)
                if let out = encoded.data(using: .utf8) {
                    return (out, paths)
                }
            }
        case .plist:
            if let value = try? PlistCodec.parse(data) {
                let (redacted, paths) = SecretRedactor.redact(value, extraKeyPatterns: extraPatterns)
                if let encoded = try? PlistCodec.encodeBinary(redacted) {
                    return (encoded, paths)
                }
            }
        default:
            break
        }

        // Fallback for markdown, text, yaml, and unparseable JSON/TOML
        if format != .plist, let text = String(data: data, encoding: .utf8) {
            let redactedText = SecretRedactor.redactInlineSecrets(text)
            if redactedText != text, let out = redactedText.data(using: .utf8) {
                return (out, ["inline"])
            }
        }
        return (data, [])
    }

    private func mergeSecretsIfStructured(
        incomingData: Data,
        existingLocalData: Data,
        format: ConfigFormat
    ) -> Data {
        switch format {
        case .json:
            let incoming = (try? JSONCodec.parse(incomingData, allowJSONC: false))
                ?? (try? JSONCodec.parse(incomingData, allowJSONC: true))
            let local = (try? JSONCodec.parse(existingLocalData, allowJSONC: false))
                ?? (try? JSONCodec.parse(existingLocalData, allowJSONC: true))
            if let incoming, let local {
                let merged = SecretRedactor.mergePreservingLocalSecrets(incoming: incoming, existingLocal: local)
                if let out = try? JSONCodec.encode(merged, prettyPrinted: true) {
                    return out
                }
            }
        case .toml:
            if let inText = String(data: incomingData, encoding: .utf8),
               let exText = String(data: existingLocalData, encoding: .utf8),
               let incoming = try? TOMLCodec.parse(inText),
               let local = try? TOMLCodec.parse(exText) {
                let merged = SecretRedactor.mergePreservingLocalSecrets(incoming: incoming, existingLocal: local)
                if let out = TOMLCodec.encode(merged).data(using: .utf8) {
                    return out
                }
            }
        case .plist:
            if let incoming = try? PlistCodec.parse(incomingData),
               let local = try? PlistCodec.parse(existingLocalData) {
                let merged = SecretRedactor.mergePreservingLocalSecrets(incoming: incoming, existingLocal: local)
                if let out = try? PlistCodec.encodeBinary(merged) {
                    return out
                }
            }
        default:
            break
        }
        return incomingData
    }

    private func readableText(for data: Data, format: ConfigFormat) -> String? {
        if format == .plist {
            return try? PlistCodec.toEditableXMLString(data)
        }
        return String(data: data, encoding: .utf8)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func timestampString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
