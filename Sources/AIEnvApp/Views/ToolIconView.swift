import AIEnvCore
import AppKit
import SwiftUI

@MainActor
private final class ToolIconCache {
    static let shared = ToolIconCache()

    private var bundledCache: [String: NSImage] = [:]
    private var bundledMissed: Set<String> = []
    private var nativeAppCache: [String: NSImage] = [:]
    private var nativeAppMissed: Set<String> = []

    private static let appBundleNamesByToolId: [String: [String]] = [
        "claude-desktop": ["Claude.app"],
        "chatgpt-desktop": ["ChatGPT.app", "ChatGPT Classic.app"],
        "codex": ["Codex.app"],
        "cursor": ["Cursor.app"],
        "antigravity": ["Antigravity.app", "Antigravity IDE.app"],
        "devin": ["Devin.app"],
        "windsurf": ["Windsurf.app"],
        "kiro": ["Kiro.app"],
        "vscode-mcp": ["Visual Studio Code.app", "Visual Studio Code - Insiders.app"],
        "lm-studio": ["LM Studio.app"],
        "ollama": ["Ollama.app"],
        "zed-ai": ["Zed.app"],
        "warp": ["Warp.app"],
        "perplexity": ["Perplexity.app"],
        "raycast": ["Raycast.app"]
    ]

    func bundledIcon(
        forToolId toolId: String,
        provider: String,
        appearance: ProviderIconAppearance
    ) -> (image: NSImage, roundedSquareCrop: Bool)? {
        guard let resourceName = ProviderIconCatalog.resourceName(
            forToolId: toolId,
            provider: provider,
            appearance: appearance
        ) else {
            return nil
        }

        let roundedCrop = ProviderIconCatalog.usesRoundedSquareCrop(forResourceName: resourceName)
        if let cached = bundledCache[resourceName] {
            return (cached, roundedCrop)
        }
        if bundledMissed.contains(resourceName) {
            return nil
        }

        guard let url = ProviderIconCatalog.iconURL(
            forToolId: toolId,
            provider: provider,
            appearance: appearance
        ),
        let image = NSImage(contentsOf: url) else {
            bundledMissed.insert(resourceName)
            return nil
        }

        bundledCache[resourceName] = image
        return (image, roundedCrop)
    }

    func nativeAppIcon(for toolId: String) -> NSImage? {
        let key = toolId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let cached = nativeAppCache[key] { return cached }
        if nativeAppMissed.contains(key) { return nil }

        guard let candidates = Self.appBundleNamesByToolId[key] else {
            nativeAppMissed.insert(key)
            return nil
        }

        let fm = FileManager.default
        let appDirs = [
            "/Applications",
            NSHomeDirectory() + "/Applications"
        ]

        for dir in appDirs {
            for bundleName in candidates {
                let path = "\(dir)/\(bundleName)"
                if fm.fileExists(atPath: path) {
                    let img = NSWorkspace.shared.icon(forFile: path)
                    nativeAppCache[key] = img
                    return img
                }
            }
        }

        nativeAppMissed.insert(key)
        return nil
    }
}

struct ToolIconView: View {
    let toolId: String
    let provider: String
    let fallbackSymbol: String
    var size: CGFloat = 22

    @Environment(\.colorScheme) private var colorScheme

    private var iconAppearance: ProviderIconAppearance {
        colorScheme == .dark ? .dark : .light
    }

    var body: some View {
        if let bundled = ToolIconCache.shared.bundledIcon(
            forToolId: toolId,
            provider: provider,
            appearance: iconAppearance
        ) {
            bundledImageView(image: bundled.image, roundedSquareCrop: bundled.roundedSquareCrop)
        } else if let nativeIcon = ToolIconCache.shared.nativeAppIcon(for: toolId) {
            Image(nsImage: nativeIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            fallbackBadgeView
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func bundledImageView(image: NSImage, roundedSquareCrop: Bool) -> some View {
        let radius = max(3, size * 0.22)
        if roundedSquareCrop {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else if size <= 16 {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))

                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(max(1.5, size * 0.14))
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: max(0.5, size * 0.03))
            )
        }
    }

    private var fallbackBadgeView: some View {
        let radius = max(3, size * 0.22)
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.secondary.opacity(0.16))

            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: max(0.5, size * 0.03))
        )
    }
}
