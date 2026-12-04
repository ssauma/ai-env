import Foundation

public enum CoreResourceBundle {
    /// Resolves a bundled resource safely whether running via SwiftPM, inside `AIEnv.app`, or via helper binary `Contents/MacOS/ai-env-mcp`.
    public static func findResourceURL(name: String, extension ext: String, subdirectory: String? = nil) -> URL? {
        let candidates: [Bundle?] = [
            // 1. Sibling ../Resources/AIEnv_AIEnvCore.bundle (helper binary in Contents/MacOS/)
            Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Resources/AIEnv_AIEnvCore.bundle")),
            // 2. App bundle Contents/Resources/AIEnv_AIEnvCore.bundle
            Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AIEnv_AIEnvCore.bundle")),
            // 3. Executable directory sibling AIEnv_AIEnvCore.bundle
            Bundle.main.executableURL.flatMap {
                Bundle(url: $0.deletingLastPathComponent().appendingPathComponent("AIEnv_AIEnvCore.bundle"))
            },
            // 4. Executable inside Contents/MacOS -> ../Resources/AIEnv_AIEnvCore.bundle
            Bundle.main.executableURL.flatMap {
                Bundle(url: $0.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/AIEnv_AIEnvCore.bundle"))
            }
        ]

        for candidate in candidates {
            guard let bundle = candidate else { continue }
            if let sub = subdirectory, let url = bundle.url(forResource: name, withExtension: ext, subdirectory: sub) {
                return url
            }
            if let url = bundle.url(forResource: name, withExtension: ext) {
                return url
            }
        }

        if let sub = subdirectory, let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: sub) {
            return url
        }
        return Bundle.module.url(forResource: name, withExtension: ext)
    }
}

public struct SkillInstallStatus: Sendable, Equatable {
    public let sharedSkillPath: String
    public let isSharedSkillInstalled: Bool
    public let isLinkedInClaude: Bool
    public let isLinkedInCodex: Bool
    public let isLinkedInCursor: Bool

    public init(
        sharedSkillPath: String,
        isSharedSkillInstalled: Bool,
        isLinkedInClaude: Bool,
        isLinkedInCodex: Bool,
        isLinkedInCursor: Bool
    ) {
        self.sharedSkillPath = sharedSkillPath
        self.isSharedSkillInstalled = isSharedSkillInstalled
        self.isLinkedInClaude = isLinkedInClaude
        self.isLinkedInCodex = isLinkedInCodex
        self.isLinkedInCursor = isLinkedInCursor
    }
}

public struct SkillInstallResult: Sendable, Equatable {
    public let skillFilePath: String
    public let linkedPaths: [String]
    public let skippedLinks: [String]

    public init(skillFilePath: String, linkedPaths: [String], skippedLinks: [String]) {
        self.skillFilePath = skillFilePath
        self.linkedPaths = linkedPaths
        self.skippedLinks = skippedLinks
    }
}

public enum LLMIntegrationError: Error, LocalizedError, Sendable {
    case bundledSkillMissing

    public var errorDescription: String? {
        switch self {
        case .bundledSkillMissing:
            return "Bundled ai-env-skill.md could not be found in AIEnvCore resources."
        }
    }
}

public enum LLMIntegrationService {
    public static func loadBundledSkillMarkdown() throws -> String {
        let url = CoreResourceBundle.findResourceURL(name: "ai-env-skill", extension: "md", subdirectory: "skills")
            ?? CoreResourceBundle.findResourceURL(name: "ai-env-skill", extension: "md")
        guard let url else {
            throw LLMIntegrationError.bundledSkillMissing
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func mcpServerBinaryPath(appBundleURL: URL = Bundle.main.bundleURL) -> String {
        let appMacOS = appBundleURL.appendingPathComponent("Contents/MacOS/ai-env-mcp")
        if FileManager.default.isExecutableFile(atPath: appMacOS.path) {
            return appMacOS.path
        }

        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let sibling = execDir.appendingPathComponent("ai-env-mcp")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling.path
            }
        }

        let standardApplications = URL(fileURLWithPath: "/Applications/AIEnv.app/Contents/MacOS/ai-env-mcp")
        if FileManager.default.isExecutableFile(atPath: standardApplications.path) {
            return standardApplications.path
        }

        // Default expected path inside .app bundle (or sibling)
        if appBundleURL.pathExtension == "app" {
            return appMacOS.path
        }
        return Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("ai-env-mcp").path ?? "/Applications/AIEnv.app/Contents/MacOS/ai-env-mcp"
    }

    public static func generateJSONSnippet(binaryPath: String) -> String {
        let payload = ConfigValue.object([
            "mcpServers": .object([
                "ai-env": .object([
                    "command": .string(binaryPath)
                ])
            ])
        ])
        return (try? JSONCodec.encodeString(payload, prettyPrinted: true)) ?? "{\n  \"mcpServers\": {\n    \"ai-env\": { \"command\": \"\(binaryPath)\" }\n  }\n}\n"
    }

    public static func generateTOMLSnippet(binaryPath: String) -> String {
        """
        [mcp_servers.ai-env]
        command = \(TOMLCodec.formatInlineValue(.string(binaryPath)))
        """
    }

    public static func skillInstallationStatus(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> SkillInstallStatus {
        let fm = FileManager.default
        let sharedURL = homeDirectory.appendingPathComponent(".agents/skills/ai-env/SKILL.md")
        let claudeLink = homeDirectory.appendingPathComponent(".claude/skills/ai-env")
        let codexLink = homeDirectory.appendingPathComponent(".codex/skills/ai-env")
        let cursorLink = homeDirectory.appendingPathComponent(".cursor/skills/ai-env")

        return SkillInstallStatus(
            sharedSkillPath: PathUtilities.contractTilde(sharedURL, homeDirectory: homeDirectory),
            isSharedSkillInstalled: fm.fileExists(atPath: sharedURL.path),
            isLinkedInClaude: PathUtilities.entryExists(at: claudeLink),
            isLinkedInCodex: PathUtilities.entryExists(at: codexLink),
            isLinkedInCursor: PathUtilities.entryExists(at: cursorLink)
        )
    }

    @discardableResult
    public static func installSkill(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        linkToClaude: Bool = true,
        linkToCodex: Bool = true,
        linkToCursor: Bool = true
    ) throws -> SkillInstallResult {
        let fm = FileManager.default
        let markdown = try loadBundledSkillMarkdown()
        let skillDir = homeDirectory.appendingPathComponent(".agents/skills/ai-env", isDirectory: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")

        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        guard let data = markdown.data(using: .utf8) else {
            throw ConfigCodecError.invalidUTF8
        }
        try PathUtilities.atomicWrite(data: data, to: skillFile)

        var linkedPaths: [String] = []
        var skippedLinks: [String] = []

        let targets: [(enabled: Bool, baseDir: String)] = [
            (linkToClaude, ".claude"),
            (linkToCodex, ".codex"),
            (linkToCursor, ".cursor")
        ]

        for (enabled, baseDir) in targets where enabled {
            let toolRoot = homeDirectory.appendingPathComponent(baseDir, isDirectory: true)
            guard fm.fileExists(atPath: toolRoot.path) else {
                skippedLinks.append("~\(baseDir) not detected")
                continue
            }
            let skillsDir = toolRoot.appendingPathComponent("skills", isDirectory: true)
            try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)
            let linkURL = skillsDir.appendingPathComponent("ai-env")
            let symInfo = PathUtilities.inspectSymlink(at: linkURL)
            if symInfo.isSymlink {
                try? fm.removeItem(at: linkURL)
            } else if PathUtilities.entryExists(at: linkURL) {
                skippedLinks.append("~\(baseDir)/skills/ai-env exists as non-symlink")
                continue
            }
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: "../../.agents/skills/ai-env")
            linkedPaths.append(PathUtilities.contractTilde(linkURL, homeDirectory: homeDirectory))
        }

        return SkillInstallResult(
            skillFilePath: PathUtilities.contractTilde(skillFile, homeDirectory: homeDirectory),
            linkedPaths: linkedPaths,
            skippedLinks: skippedLinks
        )
    }

    public static func uninstallSkill(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let fm = FileManager.default
        let sharedDir = homeDirectory.appendingPathComponent(".agents/skills/ai-env", isDirectory: true)
        if PathUtilities.entryExists(at: sharedDir) {
            try fm.removeItem(at: sharedDir)
        }

        for baseDir in [".claude", ".codex", ".cursor"] {
            let linkURL = homeDirectory.appendingPathComponent("\(baseDir)/skills/ai-env")
            let symInfo = PathUtilities.inspectSymlink(at: linkURL)
            if symInfo.isSymlink, (symInfo.target ?? "").contains(".agents/skills/ai-env") {
                try? fm.removeItem(at: linkURL)
            }
        }
    }
}
