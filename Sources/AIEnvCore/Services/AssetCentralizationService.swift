import CryptoKit
import Foundation

public enum AssetCentralizationError: Error, LocalizedError, Sendable {
    case missingSourceAsset(String)
    case missingTargetDirectory(String)
    case brokenSourceSymlink(String)
    case hubCopyFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .missingSourceAsset(msg): return msg
        case let .missingTargetDirectory(msg): return msg
        case let .brokenSourceSymlink(msg): return msg
        case let .hubCopyFailed(msg): return msg
        }
    }
}

public final class AssetCentralizationService: Sendable {
    public let homeDirectory: URL
    public let backupRootDirectory: URL

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        backupRootDirectory: URL? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.backupRootDirectory = backupRootDirectory ?? homeDirectory
            .appendingPathComponent(".ai-env/centralize-backups", isDirectory: true)
    }

    public var canonicalSkillsHubURL: URL {
        homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true)
    }

    public func canonicalHubURL(for kind: ConfigItemKind) -> URL {
        switch kind {
        case .skills:
            return canonicalSkillsHubURL
        default:
            return homeDirectory.appendingPathComponent(".agents/\(kind.rawValue)", isDirectory: true)
        }
    }

    // MARK: - Analysis

    public func analyze(scan: ScanResult, kind: ConfigItemKind = .skills) -> CentralizationReport {
        let capableTools = findCapableTools(in: scan, kind: kind)
        guard !capableTools.isEmpty else { return .empty }

        let toolColumns = capableTools.map {
            ComparisonToolColumn(
                id: $0.tool.id,
                name: $0.tool.rule.name,
                provider: $0.tool.rule.provider,
                symbolName: $0.tool.rule.symbolName
            )
        }

        let hubDir = canonicalHubURL(for: kind)
        let fm = FileManager.default

        // Collect all asset names across capable tools + canonical hub
        var locationsByName: [String: [AssetLocationEntry]] = [:]

        for cap in capableTools {
            let dirURL = cap.item.resolvedURL
            guard PathUtilities.isDirectory(at: dirURL),
                  let children = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsPackageDescendants]) else {
                continue
            }

            for childURL in children {
                let name = childURL.lastPathComponent
                if name == ".DS_Store" { continue }
                if PathUtilities.matchesAnyPattern(name, patterns: cap.item.rule.excludePatterns) { continue }

                let symInfo = PathUtilities.inspectSymlink(at: childURL)
                let state: AssetCellState
                if symInfo.isSymlink {
                    if symInfo.isBroken {
                        state = .brokenLink(target: symInfo.target ?? "unknown")
                    } else {
                        state = .linked(target: symInfo.target ?? "")
                    }
                } else {
                    state = .localCopy
                }

                let attrs = try? fm.attributesOfItem(atPath: childURL.path)
                let modDate = attrs?[.modificationDate] as? Date
                let sizeBytes = computeShallowSize(at: childURL, isSymlink: symInfo.isSymlink)

                locationsByName[name, default: []].append(AssetLocationEntry(
                    toolId: cap.tool.id,
                    toolName: cap.tool.rule.name,
                    itemId: cap.item.rule.id,
                    directoryURL: dirURL,
                    entryURL: childURL,
                    state: state,
                    contentHash: nil,
                    modifiedAt: modDate,
                    sizeBytes: sizeBytes
                ))
            }
        }

        var candidates: [CentralizationCandidate] = []
        let sortedNames = locationsByName.keys.sorted { $0.lowercased() < $1.lowercased() }

        for name in sortedNames {
            var entries = locationsByName[name] ?? []
            let localCopyCount = entries.filter(\.isLocalCopy).count

            // Performance optimization: only hash contents when >= 2 local copies exist
            if localCopyCount >= 2 {
                entries = entries.map { entry in
                    guard entry.isLocalCopy else { return entry }
                    let hash = computeDeterministicHash(at: entry.entryURL)
                    return AssetLocationEntry(
                        toolId: entry.toolId,
                        toolName: entry.toolName,
                        itemId: entry.itemId,
                        directoryURL: entry.directoryURL,
                        entryURL: entry.entryURL,
                        state: entry.state,
                        contentHash: hash,
                        modifiedAt: entry.modifiedAt,
                        sizeBytes: entry.sizeBytes
                    )
                }
            }

            let presentToolIds = Set(entries.map(\.toolId))
            let missingToolIds = capableTools
                .map(\.tool.id)
                .filter { !presentToolIds.contains($0) && $0 != "shared-agents" }

            let hubHasCopy = entries.contains { $0.toolId == "shared-agents" && !$0.isBrokenSymlink }
            let brokenCount = entries.filter(\.isBrokenSymlink).count
            let localCopies = entries.filter(\.isLocalCopy)

            let status: AssetCentralizationStatus
            if brokenCount > 0 {
                status = .hasBrokenLinks
            } else if localCopies.count >= 2 {
                let hashes = Set(localCopies.compactMap(\.contentHash))
                status = hashes.count <= 1 ? .identicalDuplicates : .divergedDuplicates
            } else if localCopies.count == 1 && !hubHasCopy {
                status = .singleLocalCopy
            } else if !missingToolIds.isEmpty {
                status = .partialSymlinkCoverage
            } else {
                status = .centralized
            }

            let recommendedSourceId: String?
            if let hubEntry = entries.first(where: { $0.toolId == "shared-agents" && !$0.isBrokenSymlink }) {
                if status == .divergedDuplicates {
                    // If diverged, recommend newest local copy by modification date
                    let newest = localCopies.max { ($0.modifiedAt ?? .distantPast) < ($1.modifiedAt ?? .distantPast) }
                    recommendedSourceId = newest?.toolId ?? hubEntry.toolId
                } else {
                    recommendedSourceId = hubEntry.toolId
                }
            } else {
                let newest = localCopies.max { ($0.modifiedAt ?? .distantPast) < ($1.modifiedAt ?? .distantPast) }
                recommendedSourceId = newest?.toolId ?? entries.first(where: { !$0.isBrokenSymlink })?.toolId
            }

            candidates.append(CentralizationCandidate(
                assetName: name,
                kind: kind,
                status: status,
                locations: entries.sorted { $0.toolName < $1.toolName },
                canonicalHubURL: hubDir.appendingPathComponent(name),
                hubHasCopy: hubHasCopy,
                missingToolIds: missingToolIds,
                recommendedSourceToolId: recommendedSourceId
            ))
        }

        // Sort priority: diverged -> identical -> broken -> single -> partial -> centralized
        let sortedCandidates = candidates.sorted { lhs, rhs in
            let lPrio = statusPriority(lhs.status)
            let rPrio = statusPriority(rhs.status)
            if lPrio != rPrio { return lPrio < rPrio }
            return lhs.assetName.lowercased() < rhs.assetName.lowercased()
        }

        return CentralizationReport(candidates: sortedCandidates, skillCapableTools: toolColumns)
    }

    // MARK: - Centralization & Symlinking Mutations

    @discardableResult
    public func centralize(
        assetName: String,
        kind: ConfigItemKind = .skills,
        sourceToolId: String,
        targetToolIds: [String],
        scan: ScanResult
    ) throws -> CentralizationActionResult {
        let fm = FileManager.default
        let capable = findCapableTools(in: scan, kind: kind)
        let capableById = Dictionary(uniqueKeysWithValues: capable.map { ($0.tool.id, $0) })

        let hubDir = canonicalHubURL(for: kind)
        let hubAssetURL = hubDir.appendingPathComponent(assetName)

        let sourceURL: URL
        if sourceToolId == "shared-agents" {
            sourceURL = hubAssetURL
        } else if let cap = capableById[sourceToolId] {
            sourceURL = cap.item.resolvedURL.appendingPathComponent(assetName)
        } else {
            throw AssetCentralizationError.missingSourceAsset("Tool '\(sourceToolId)' does not support \(kind.displayName).")
        }

        let sourceSym = PathUtilities.inspectSymlink(at: sourceURL)
        if sourceSym.isSymlink && sourceSym.isBroken {
            throw AssetCentralizationError.brokenSourceSymlink("Source '\(sourceURL.path)' is a broken symlink.")
        }
        guard PathUtilities.entryExists(at: sourceURL) else {
            throw AssetCentralizationError.missingSourceAsset("Source asset '\(assetName)' does not exist in \(sourceToolId).")
        }

        // Resolve real underlying URL if source itself is a valid symlink
        let resolvedSourceURL = sourceURL.resolvingSymlinksInPath()

        try fm.createDirectory(at: hubDir, withIntermediateDirectories: true)

        var backupDirURL: URL?
        func ensureBackupDir() throws -> URL {
            if let existing = backupDirURL { return existing }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let stamp = formatter.string(from: Date())
            let suffix = String(UUID().uuidString.prefix(6)).lowercased()
            let safeName = assetName.replacingOccurrences(of: "/", with: "_")
            let dir = backupRootDirectory.appendingPathComponent("\(stamp)-\(suffix)-\(safeName)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            backupDirURL = dir
            return dir
        }

        var replacedCount = 0

        // Copy source into canonical hub if needed
        if resolvedSourceURL.standardizedFileURL.path != hubAssetURL.standardizedFileURL.path {
            if PathUtilities.entryExists(at: hubAssetURL) {
                let hubSym = PathUtilities.inspectSymlink(at: hubAssetURL)
                if !hubSym.isSymlink {
                    let bDir = try ensureBackupDir()
                    let backupDest = bDir.appendingPathComponent("shared-agents-\(assetName)")
                    try fm.copyItem(at: hubAssetURL, to: backupDest)
                    replacedCount += 1
                }
                try fm.removeItem(at: hubAssetURL)
            }
            try fm.copyItem(at: resolvedSourceURL, to: hubAssetURL)
        }

        guard fm.fileExists(atPath: hubAssetURL.path) else {
            throw AssetCentralizationError.hubCopyFailed("Canonical hub copy at '\(hubAssetURL.path)' is missing.")
        }

        var createdLinksCount = 0
        for targetId in targetToolIds where targetId != "shared-agents" {
            guard let targetCap = capableById[targetId] else { continue }
            let targetParentDir = targetCap.item.resolvedURL
            if targetParentDir.standardizedFileURL.path == hubDir.standardizedFileURL.path {
                continue
            }

            try fm.createDirectory(at: targetParentDir, withIntermediateDirectories: true)
            let targetEntryURL = targetParentDir.appendingPathComponent(assetName)
            let destPath = preferredSymlinkDestination(from: targetParentDir, toHubAsset: hubAssetURL)

            if PathUtilities.entryExists(at: targetEntryURL) {
                let sym = PathUtilities.inspectSymlink(at: targetEntryURL)
                if sym.isSymlink && !sym.isBroken {
                    let resolvedExisting = targetEntryURL.resolvingSymlinksInPath().standardizedFileURL.path
                    if resolvedExisting == hubAssetURL.standardizedFileURL.path {
                        // Already cleanly linked to hub
                        continue
                    }
                    try fm.removeItem(at: targetEntryURL)
                } else if sym.isSymlink && sym.isBroken {
                    try fm.removeItem(at: targetEntryURL)
                } else {
                    // Local copy -> back up before replacing with symlink
                    let bDir = try ensureBackupDir()
                    let toolBackupDir = bDir.appendingPathComponent(targetId, isDirectory: true)
                    try fm.createDirectory(at: toolBackupDir, withIntermediateDirectories: true)
                    let backupDest = toolBackupDir.appendingPathComponent(assetName)
                    if fm.fileExists(atPath: backupDest.path) {
                        try fm.removeItem(at: backupDest)
                    }
                    try fm.copyItem(at: targetEntryURL, to: backupDest)
                    try fm.removeItem(at: targetEntryURL)
                    replacedCount += 1
                }
            }

            try fm.createSymbolicLink(atPath: targetEntryURL.path, withDestinationPath: destPath)
            createdLinksCount += 1
        }

        return CentralizationActionResult(
            assetName: assetName,
            hubPath: PathUtilities.contractTilde(hubAssetURL, homeDirectory: homeDirectory),
            replacedCopiesCount: replacedCount,
            createdLinksCount: createdLinksCount,
            backupDirectory: backupDirURL?.path
        )
    }

    @discardableResult
    public func linkAssetToTool(
        assetName: String,
        kind: ConfigItemKind = .skills,
        targetToolId: String,
        scan: ScanResult
    ) throws -> CentralizationActionResult {
        let report = analyze(scan: scan, kind: kind)
        guard let candidate = report.candidate(named: assetName) else {
            throw AssetCentralizationError.missingSourceAsset("Asset '\(assetName)' was not found in any tool.")
        }

        if candidate.hubHasCopy {
            return try centralize(
                assetName: assetName,
                kind: kind,
                sourceToolId: "shared-agents",
                targetToolIds: [targetToolId],
                scan: scan
            )
        }

        guard let sourceId = candidate.recommendedSourceToolId ?? candidate.localCopyLocations.first?.toolId else {
            throw AssetCentralizationError.missingSourceAsset("No valid source copy found for '\(assetName)'.")
        }

        return try centralize(
            assetName: assetName,
            kind: kind,
            sourceToolId: sourceId,
            targetToolIds: [sourceId, targetToolId],
            scan: scan
        )
    }

    @discardableResult
    public func centralizeAllIdenticalDuplicates(
        report: CentralizationReport,
        scan: ScanResult
    ) throws -> BatchCentralizationResult {
        let identicals = report.candidates.filter { $0.status == .identicalDuplicates }
        var processed = 0
        var replaced = 0
        var linked = 0
        var lastBackup: String?

        for candidate in identicals {
            let sourceId = candidate.hubHasCopy
                ? "shared-agents"
                : (candidate.recommendedSourceToolId ?? candidate.localCopyLocations.first?.toolId ?? "shared-agents")
            let targets = candidate.locations
                .filter { $0.toolId != "shared-agents" }
                .map(\.toolId)
            let res = try centralize(
                assetName: candidate.assetName,
                kind: candidate.kind,
                sourceToolId: sourceId,
                targetToolIds: targets,
                scan: scan
            )
            processed += 1
            replaced += res.replacedCopiesCount
            linked += res.createdLinksCount
            if let b = res.backupDirectory { lastBackup = b }
        }

        return BatchCentralizationResult(
            processedCount: processed,
            replacedCopiesCount: replaced,
            createdLinksCount: linked,
            backupDirectory: lastBackup
        )
    }

    @discardableResult
    public func linkAllHubSkills(
        to targetToolIds: [String],
        report: CentralizationReport,
        scan: ScanResult
    ) throws -> BatchCentralizationResult {
        var processed = 0
        var linked = 0

        for candidate in report.candidates where candidate.hubHasCopy {
            let missingTargets = candidate.missingToolIds.filter { targetToolIds.contains($0) }
            guard !missingTargets.isEmpty else { continue }
            let res = try centralize(
                assetName: candidate.assetName,
                kind: candidate.kind,
                sourceToolId: "shared-agents",
                targetToolIds: missingTargets,
                scan: scan
            )
            processed += 1
            linked += res.createdLinksCount
        }

        return BatchCentralizationResult(
            processedCount: processed,
            replacedCopiesCount: 0,
            createdLinksCount: linked,
            backupDirectory: nil
        )
    }

    // MARK: - Helpers

    private struct CapableTool {
        let tool: ScannedTool
        let item: ScannedItem
    }

    private func findCapableTools(in scan: ScanResult, kind: ConfigItemKind) -> [CapableTool] {
        var list: [CapableTool] = []
        for tool in scan.tools where tool.rule.enabled && (tool.isInstalled || tool.id == "shared-agents") {
            if let item = tool.items.first(where: { $0.rule.kind == kind && $0.rule.format == .directory }) {
                list.append(CapableTool(tool: tool, item: item))
            }
        }
        return list
    }

    private func preferredSymlinkDestination(from targetParentDir: URL, toHubAsset hubAssetURL: URL) -> String {
        let hubParent = hubAssetURL.deletingLastPathComponent().standardizedFileURL.path
        let stdTargetParent = targetParentDir.standardizedFileURL.path
        let stdHome = homeDirectory.standardizedFileURL.path

        // Check standard ~/.tool/skills -> ../../.agents/skills/<name>
        let parentOfTarget = targetParentDir.deletingLastPathComponent().standardizedFileURL.path
        let grandParent = targetParentDir.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
        if grandParent == stdHome,
           hubParent == homeDirectory.appendingPathComponent(".agents/skills").standardizedFileURL.path,
           parentOfTarget != stdHome {
            return "../../.agents/skills/\(hubAssetURL.lastPathComponent)"
        }
        if stdTargetParent == homeDirectory.appendingPathComponent(".gemini/antigravity/skills").standardizedFileURL.path,
           hubParent == homeDirectory.appendingPathComponent(".agents/skills").standardizedFileURL.path {
            return "../../../.agents/skills/\(hubAssetURL.lastPathComponent)"
        }
        return hubAssetURL.standardizedFileURL.path
    }

    private func computeShallowSize(at url: URL, isSymlink: Bool) -> Int64 {
        if isSymlink { return 0 }
        let fm = FileManager.default
        if !PathUtilities.isDirectory(at: url) {
            return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    func computeDeterministicHash(at url: URL) -> String {
        var hasher = SHA256()

        let rootSym = PathUtilities.inspectSymlink(at: url)
        if rootSym.isSymlink {
            hasher.update(data: Data(("L:" + (rootSym.target ?? "")).utf8))
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        if !PathUtilities.isDirectory(at: url) {
            if let data = try? PathUtilities.safeReadData(at: url) {
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        var visitedCanonicalPaths: Set<String> = []
        var relativeItems: [(rel: String, url: URL, symlink: SymlinkInfo, isDir: Bool)] = []
        collectHashEntries(
            in: url,
            relativePrefix: "",
            visitedCanonicalPaths: &visitedCanonicalPaths,
            into: &relativeItems
        )
        relativeItems.sort { $0.rel < $1.rel }

        for item in relativeItems {
            hasher.update(data: Data(item.rel.utf8))
            if item.symlink.isSymlink {
                hasher.update(data: Data(("L:" + (item.symlink.target ?? "")).utf8))
            } else if !item.isDir {
                hasher.update(data: Data("F:".utf8))
                if let data = try? PathUtilities.safeReadData(at: item.url) {
                    hasher.update(data: data)
                }
            } else {
                hasher.update(data: Data("D".utf8))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func collectHashEntries(
        in dirURL: URL,
        relativePrefix: String,
        visitedCanonicalPaths: inout Set<String>,
        into items: inout [(rel: String, url: URL, symlink: SymlinkInfo, isDir: Bool)]
    ) {
        let canonical = dirURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard visitedCanonicalPaths.insert(canonical).inserted else {
            return
        }

        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }

        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            if name == ".DS_Store" || name == ".git" { continue }
            let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let sym = PathUtilities.inspectSymlink(at: child)
            if sym.isSymlink {
                items.append((rel, child, sym, false))
            } else if PathUtilities.isDirectory(at: child) {
                items.append((rel, child, sym, true))
                collectHashEntries(
                    in: child,
                    relativePrefix: rel,
                    visitedCanonicalPaths: &visitedCanonicalPaths,
                    into: &items
                )
            } else {
                items.append((rel, child, sym, false))
            }
        }
    }

    private func statusPriority(_ status: AssetCentralizationStatus) -> Int {
        switch status {
        case .divergedDuplicates: return 0
        case .identicalDuplicates: return 1
        case .hasBrokenLinks: return 2
        case .singleLocalCopy: return 3
        case .partialSymlinkCoverage: return 4
        case .centralized: return 5
        }
    }
}
