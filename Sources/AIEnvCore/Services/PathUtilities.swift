import Foundation

public struct SymlinkInfo: Sendable, Equatable, Hashable {
    public let isSymlink: Bool
    public let target: String?
    public let isBroken: Bool

    public init(isSymlink: Bool, target: String? = nil, isBroken: Bool = false) {
        self.isSymlink = isSymlink
        self.target = target
        self.isBroken = isBroken
    }

    public static let notSymlink = SymlinkInfo(isSymlink: false)
}

public enum PathReadError: Error, LocalizedError, Sendable, Equatable {
    case fileTooLarge(path: String, sizeBytes: Int64, maxBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case let .fileTooLarge(path, sizeBytes, maxBytes):
            return "File '\(path)' (\(sizeBytes) bytes) exceeds maximum allowed read limit (\(maxBytes) bytes)."
        }
    }
}

public enum PathUtilities {
    public static let defaultMaxReadBytes: Int64 = 10_485_760 // 10 MB

    /// Expands leading `~` or `~/` using the provided `homeDirectory`.
    public static func expandTilde(_ path: String, homeDirectory: URL) -> URL {
        if path == "~" {
            return homeDirectory
        }
        if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))
            return homeDirectory.appendingPathComponent(suffix)
        }
        return URL(fileURLWithPath: path)
    }

    /// Contracts a URL inside `homeDirectory` back to `~/...`.
    public static func contractTilde(_ url: URL, homeDirectory: URL) -> String {
        let stdPath = url.standardizedFileURL.path
        let stdHome = homeDirectory.standardizedFileURL.path
        if stdPath == stdHome {
            return "~"
        }
        let prefix = stdHome.hasSuffix("/") ? stdHome : stdHome + "/"
        if stdPath.hasPrefix(prefix) {
            return "~/" + String(stdPath.dropFirst(prefix.count))
        }
        return stdPath
    }

    /// Matches a wildcard pattern (`*` and `?`) against `text`.
    public static func matchesPattern(_ text: String, pattern: String, caseInsensitive: Bool = true) -> Bool {
        if pattern == "*" { return true }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
            .replacingOccurrences(of: "\\?", with: ".")
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: "^\(escaped)$", options: options) else {
            return text == pattern
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    public static func matchesAnyPattern(_ text: String, patterns: [String], caseInsensitive: Bool = true) -> Bool {
        patterns.contains { matchesPattern(text, pattern: $0, caseInsensitive: caseInsensitive) }
    }

    /// Inspects whether `url` is a symbolic link without dereferencing it, and checks whether its target exists.
    public static func inspectSymlink(at url: URL) -> SymlinkInfo {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeSymbolicLink else {
            return .notSymlink
        }

        let target = try? fm.destinationOfSymbolicLink(atPath: url.path)
        var isBroken = true
        if let target {
            let resolvedURL: URL
            if target.hasPrefix("/") {
                resolvedURL = URL(fileURLWithPath: target)
            } else {
                resolvedURL = url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
            }
            isBroken = !fm.fileExists(atPath: resolvedURL.path)
        }
        return SymlinkInfo(isSymlink: true, target: target, isBroken: isBroken)
    }

    /// Checks whether a file, directory, or symlink entry itself exists (including broken symlinks).
    public static func entryExists(at url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            return true
        }
        return (try? fm.attributesOfItem(atPath: url.path)) != nil
    }

    public static func isDirectory(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    /// Reads file bytes up to `maxBytes`, throwing `PathReadError.fileTooLarge` if exceeded.
    public static func safeReadData(at url: URL, maxBytes: Int64 = defaultMaxReadBytes) throws -> Data {
        let fm = FileManager.default
        let resolved = url.resolvingSymlinksInPath()
        if let attrs = try? fm.attributesOfItem(atPath: resolved.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > maxBytes {
            throw PathReadError.fileTooLarge(path: url.path, sizeBytes: size, maxBytes: maxBytes)
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let limit = max(0, maxBytes)
        var buffer = Data()
        let chunkSize = 65_536
        while true {
            let remaining = Int(min(Int64(chunkSize), (limit + 1) - Int64(buffer.count)))
            if remaining <= 0 {
                break
            }
            guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                break
            }
            buffer.append(chunk)
            if Int64(buffer.count) > limit {
                throw PathReadError.fileTooLarge(path: url.path, sizeBytes: Int64(buffer.count), maxBytes: maxBytes)
            }
        }
        return buffer
    }

    /// Reads UTF-8 text up to `maxBytes`, throwing `PathReadError.fileTooLarge` or `ConfigCodecError.invalidUTF8`.
    public static func safeReadString(at url: URL, maxBytes: Int64 = defaultMaxReadBytes) throws -> String {
        let data = try safeReadData(at: url, maxBytes: maxBytes)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        return text
    }

    /// Verifies `candidateURL` stays within `rootURL` after resolving symlinks (including broken symlinks) on existing ancestors and standardizing paths.
    public static func isWithinDirectory(_ candidateURL: URL, root rootURL: URL) -> Bool {
        var visitedRoot: Set<String> = []
        var visitedCand: Set<String> = []
        guard let rootPath = canonicalPathResolvingExistingAncestors(for: rootURL, remainingHops: 16, visited: &visitedRoot),
              let candPath = canonicalPathResolvingExistingAncestors(for: candidateURL, remainingHops: 16, visited: &visitedCand) else {
            return false
        }
        let rootPrefix = rootPath == "/" ? "/" : (rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        return candPath == rootPath || candPath.hasPrefix(rootPrefix)
    }

    private static func canonicalPathResolvingExistingAncestors(
        for url: URL,
        remainingHops: Int,
        visited: inout Set<String>
    ) -> String? {
        guard remainingHops >= 0 else { return nil }
        let fm = FileManager.default
        var current = url.standardizedFileURL
        var trailingComponents: [String] = []

        while !entryExists(at: current) && current.path != "/" {
            trailingComponents.append(current.lastPathComponent)
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path {
                break
            }
            current = parent
        }

        let sym = inspectSymlink(at: current)
        var resolvedBase: URL
        if sym.isSymlink {
            guard visited.insert(current.path).inserted else {
                return nil
            }
            if !sym.isBroken {
                resolvedBase = current.resolvingSymlinksInPath().standardizedFileURL
            } else if let target = sym.target {
                let targetURL: URL
                if target.hasPrefix("/") {
                    targetURL = URL(fileURLWithPath: target)
                } else {
                    let parentPath = canonicalPathResolvingExistingAncestors(
                        for: current.deletingLastPathComponent(),
                        remainingHops: remainingHops - 1,
                        visited: &visited
                    ) ?? current.deletingLastPathComponent().standardizedFileURL.path
                    targetURL = URL(fileURLWithPath: parentPath, isDirectory: true)
                        .appendingPathComponent(target)
                        .standardizedFileURL
                }
                guard let resolvedTarget = canonicalPathResolvingExistingAncestors(
                    for: targetURL,
                    remainingHops: remainingHops - 1,
                    visited: &visited
                ) else {
                    return nil
                }
                resolvedBase = URL(fileURLWithPath: resolvedTarget)
            } else {
                resolvedBase = current.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                    .appendingPathComponent(current.lastPathComponent)
            }
        } else if fm.fileExists(atPath: current.path) {
            resolvedBase = current.resolvingSymlinksInPath().standardizedFileURL
        } else {
            resolvedBase = current.standardizedFileURL
        }

        for component in trailingComponents.reversed() {
            resolvedBase = resolvedBase.appendingPathComponent(component)
        }
        return resolvedBase.standardizedFileURL.path
    }

    /// Parses `.env` / `KEY=VALUE` lines, ignoring empty lines and `#` comments, stripping optional `export ` and matching quotes.
    public static func parseKeyValueLines(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.components(separatedBy: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIdx = line.firstIndex(of: "=") else {
                continue
            }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2 {
                if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                    value = String(value.dropFirst().dropLast())
                }
            }
            result[key] = value
        }
        return result
    }

    /// Atomically writes `data` to `url`, creating parent directories and preserving existing POSIX permissions.
    /// When `followSymlinks` is `true` and `url` is a valid non-broken symlink, writes to the resolved target to keep the symlink intact.
    public static func atomicWrite(
        data: Data,
        to url: URL,
        plistDomain: String? = nil,
        followSymlinks: Bool = false
    ) throws {
        let fm = FileManager.default
        let targetURL: URL
        if followSymlinks {
            let sym = inspectSymlink(at: url)
            if sym.isSymlink && !sym.isBroken {
                targetURL = url.resolvingSymlinksInPath()
            } else {
                targetURL = url
            }
        } else {
            targetURL = url
        }

        let parent = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        var existingPermissions: NSNumber?
        if let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
           let posix = attrs[.posixPermissions] as? NSNumber {
            existingPermissions = posix
        }

        try data.write(to: targetURL, options: .atomic)

        if let existingPermissions {
            try? fm.setAttributes([.posixPermissions: existingPermissions], ofItemAtPath: targetURL.path)
        }

        // Sync cfprefsd only when writing into the real user's ~/Library/Preferences directory.
        if let plistDomain, !plistDomain.isEmpty {
            let realPrefsDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences", isDirectory: true)
                .standardizedFileURL.path
            if targetURL.standardizedFileURL.path.hasPrefix(realPrefsDir) {
                syncPreferencesDomain(plistDomain, plistURL: targetURL)
            }
        }
    }

    public static func syncPreferencesDomain(_ domain: String, plistURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["import", domain, plistURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
