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

public enum PathUtilities {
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

    /// Atomically writes `data` to `url`, creating parent directories and preserving existing POSIX permissions.
    public static func atomicWrite(data: Data, to url: URL, plistDomain: String? = nil) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        var existingPermissions: NSNumber?
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let posix = attrs[.posixPermissions] as? NSNumber {
            existingPermissions = posix
        }

        try data.write(to: url, options: .atomic)

        if let existingPermissions {
            try? fm.setAttributes([.posixPermissions: existingPermissions], ofItemAtPath: url.path)
        }

        // Sync cfprefsd only when writing into the real user's ~/Library/Preferences directory.
        if let plistDomain, !plistDomain.isEmpty {
            let realPrefsDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences", isDirectory: true)
                .standardizedFileURL.path
            if url.standardizedFileURL.path.hasPrefix(realPrefsDir) {
                syncPreferencesDomain(plistDomain, plistURL: url)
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
