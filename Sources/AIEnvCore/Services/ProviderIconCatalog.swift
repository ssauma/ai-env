import Foundation

public enum ProviderIconAppearance: String, Sendable, CaseIterable {
    case light
    case dark
}

public enum ProviderIconCatalog: Sendable {
    private static let colorIconsByToolId: [String: String] = [
        "claude-code": "provider-claude-code",
        "claudecode": "provider-claude-code",
        "claude": "provider-claude-code",
        "claude-desktop": "provider-claude-desktop",
        "codex": "provider-codex",
        "gemini-cli": "provider-gemini-cli",
        "geminicli": "provider-gemini-cli",
        "gemini": "provider-gemini-cli",
        "antigravity": "provider-antigravity",
        "agy": "provider-antigravity",
        "devin": "provider-devin",
        "kiro": "provider-kiro",
        "aider": "provider-aider",
        "amp": "provider-amp",
        "continue": "provider-continue",
        "zed-ai": "provider-zed-ai",
        "zed": "provider-zed-ai",
        "vscode-mcp": "provider-vscode-mcp",
        "vscode": "provider-vscode-mcp"
    ]

    private static let adaptivePairsByToolId: [String: String] = [
        "chatgpt-desktop": "provider-openai",
        "chatgpt": "provider-openai",
        "openai": "provider-openai",
        "cursor": "provider-cursor",
        "windsurf": "provider-windsurf",
        "github-copilot": "provider-github-copilot",
        "copilot": "provider-github-copilot",
        "roo-code": "provider-roo-code",
        "cline": "provider-cline",
        "opencode": "provider-opencode",
        "lm-studio": "provider-lm-studio",
        "ollama": "provider-ollama",
        "shared-agents": "provider-shared-agents",
        "anthropic": "provider-anthropic"
    ]

    /// Resolves the bundled PNG resource name (without `.png` extension) for a tool ID or provider name.
    public static func resourceName(
        forToolId toolId: String,
        provider: String = "",
        appearance: ProviderIconAppearance = .light
    ) -> String? {
        let normalizedId = toolId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let suffix = appearance.rawValue

        if !normalizedId.isEmpty {
            if let colorName = colorIconsByToolId[normalizedId] {
                return colorName
            }
            if let pairPrefix = adaptivePairsByToolId[normalizedId] {
                return "\(pairPrefix)-\(suffix)"
            }
        }

        let normalizedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedProvider.isEmpty else { return nil }

        if normalizedProvider.contains("anthropic") {
            return "provider-anthropic-\(suffix)"
        }
        if normalizedProvider.contains("openai") {
            return "provider-openai-\(suffix)"
        }
        if normalizedProvider.contains("google") {
            return "provider-google"
        }
        if normalizedProvider.contains("cognition") || normalizedProvider.contains("devin") {
            return "provider-devin"
        }
        if normalizedProvider.contains("anysphere") || normalizedProvider.contains("cursor") {
            return "provider-cursor-\(suffix)"
        }
        if normalizedProvider.contains("codeium") || normalizedProvider.contains("windsurf") {
            return "provider-windsurf-\(suffix)"
        }
        if normalizedProvider.contains("github") {
            return "provider-github-copilot-\(suffix)"
        }
        if normalizedProvider.contains("aws") || normalizedProvider.contains("amazon") {
            return "provider-aws"
        }
        if normalizedProvider.contains("roo") {
            return "provider-roo-code-\(suffix)"
        }
        if normalizedProvider.contains("cline") {
            return "provider-cline-\(suffix)"
        }
        if normalizedProvider.contains("aider") {
            return "provider-aider"
        }
        if normalizedProvider == "sst" || normalizedProvider.contains("opencode") {
            return "provider-opencode-\(suffix)"
        }
        if normalizedProvider.contains("sourcegraph") || normalizedProvider == "amp" {
            return "provider-amp"
        }
        if normalizedProvider.contains("continue") {
            return "provider-continue"
        }
        if normalizedProvider.contains("zed") {
            return "provider-zed-ai"
        }
        if normalizedProvider.contains("microsoft") || normalizedProvider.contains("vscode") {
            return "provider-vscode-mcp"
        }
        if normalizedProvider.contains("element") || normalizedProvider.contains("lm studio") {
            return "provider-lm-studio-\(suffix)"
        }
        if normalizedProvider.contains("ollama") {
            return "provider-ollama-\(suffix)"
        }
        if normalizedProvider.contains("cross-provider") || normalizedProvider.contains("shared") {
            return "provider-shared-agents-\(suffix)"
        }

        return nil
    }

    /// Resolves the bundled PNG URL inside `AIEnvCore` resources for a tool ID or provider name.
    public static func iconURL(
        forToolId toolId: String,
        provider: String = "",
        appearance: ProviderIconAppearance = .light
    ) -> URL? {
        guard let name = resourceName(forToolId: toolId, provider: provider, appearance: appearance) else {
            return nil
        }
        return CoreResourceBundle.findResourceURL(name: name, extension: "png", subdirectory: "icons")
            ?? CoreResourceBundle.findResourceURL(name: name, extension: "png")
    }

    /// Returns true for opaque square app-icon assets (`aider`, `zed-ai`) that should be clipped as a rounded square directly without inner badge padding.
    public static func usesRoundedSquareCrop(forResourceName name: String) -> Bool {
        name == "provider-aider" || name == "provider-zed-ai"
    }
}
