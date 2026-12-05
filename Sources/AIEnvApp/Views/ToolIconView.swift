import AppKit
import SwiftUI

@MainActor
private final class ToolIconCache {
    static let shared = ToolIconCache()
    private var cache: [String: NSImage] = [:]
    private var missed: Set<String> = []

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
        "zed": ["Zed.app"],
        "warp": ["Warp.app"],
        "perplexity": ["Perplexity.app"],
        "raycast": ["Raycast.app"]
    ]

    func nativeAppIcon(for toolId: String) -> NSImage? {
        if let cached = cache[toolId] { return cached }
        if missed.contains(toolId) { return nil }

        guard let candidates = Self.appBundleNamesByToolId[toolId] else {
            missed.insert(toolId)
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
                    cache[toolId] = img
                    return img
                }
            }
        }

        missed.insert(toolId)
        return nil
    }
}

struct ToolIconView: View {
    let toolId: String
    let provider: String
    let fallbackSymbol: String
    var size: CGFloat = 22

    var body: some View {
        if let nativeIcon = ToolIconCache.shared.nativeAppIcon(for: toolId) {
            Image(nsImage: nativeIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            providerBadgeIcon
                .frame(width: size, height: size)
        }
    }

    private var providerBadgeIcon: some View {
        let radius = max(4, size * 0.24)
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(brandGradient)

            brandGlyph
                .foregroundStyle(.white)
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: max(0.5, size * 0.03))
        )
    }

    private var brandGradient: LinearGradient {
        let id = toolId.lowercased()
        let prov = provider.lowercased()

        let colors: [Color]
        if id == "claude-code" || id == "claude-desktop" || prov.contains("anthropic") {
            colors = [Color(red: 0.87, green: 0.48, blue: 0.34), Color(red: 0.72, green: 0.31, blue: 0.20)]
        } else if id == "codex" || id == "chatgpt-desktop" || prov.contains("openai") {
            colors = [Color(red: 0.09, green: 0.11, blue: 0.13), Color(red: 0.06, green: 0.48, blue: 0.43)]
        } else if id == "gemini-cli" || id == "antigravity" || prov.contains("google") {
            colors = [Color(red: 0.25, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.44, blue: 0.82)]
        } else if id == "cursor" || prov.contains("anysphere") {
            colors = [Color(red: 0.11, green: 0.11, blue: 0.15), Color(red: 0.27, green: 0.31, blue: 0.42)]
        } else if id == "windsurf" || prov.contains("codeium") {
            colors = [Color(red: 0.03, green: 0.71, blue: 0.82), Color(red: 0.05, green: 0.58, blue: 0.53)]
        } else if id == "github-copilot" || prov.contains("github") {
            colors = [Color(red: 0.14, green: 0.16, blue: 0.20), Color(red: 0.43, green: 0.25, blue: 0.78)]
        } else if id == "kiro" || prov.contains("aws") {
            colors = [Color(red: 0.52, green: 0.23, blue: 0.93), Color(red: 0.36, green: 0.13, blue: 0.74)]
        } else if id == "roo-code" || prov.contains("roo") {
            colors = [Color(red: 0.43, green: 0.16, blue: 0.85), Color(red: 0.85, green: 0.47, blue: 0.05)]
        } else if id == "aider" || prov.contains("aider") {
            colors = [Color(red: 0.08, green: 0.50, blue: 0.24), Color(red: 0.13, green: 0.72, blue: 0.38)]
        } else if id == "continue" || prov.contains("continue") {
            colors = [Color(red: 0.12, green: 0.16, blue: 0.23), Color(red: 0.06, green: 0.60, blue: 0.88)]
        } else if id == "vscode-mcp" || prov.contains("microsoft") {
            colors = [Color(red: 0.00, green: 0.48, blue: 0.80), Color(red: 0.00, green: 0.35, blue: 0.62)]
        } else if id == "lm-studio" || prov.contains("element") {
            colors = [Color(red: 0.31, green: 0.27, blue: 0.90), Color(red: 0.55, green: 0.30, blue: 0.93)]
        } else if id == "ollama" || prov.contains("ollama") {
            colors = [Color(red: 0.14, green: 0.16, blue: 0.20), Color(red: 0.26, green: 0.29, blue: 0.34)]
        } else if id == "shared-agents" {
            colors = [Color(red: 0.15, green: 0.39, blue: 0.92), Color(red: 0.49, green: 0.23, blue: 0.93)]
        } else if id == "devin" || prov.contains("cognition") {
            colors = [Color(red: 0.08, green: 0.62, blue: 0.60), Color(red: 0.14, green: 0.36, blue: 0.75)]
        } else {
            colors = [Color(red: 0.25, green: 0.32, blue: 0.44), Color(red: 0.16, green: 0.21, blue: 0.31)]
        }

        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @ViewBuilder
    private var brandGlyph: some View {
        let id = toolId.lowercased()
        let innerSize = size * 0.58

        if id == "claude-code" || id == "claude-desktop" || provider.lowercased().contains("anthropic") {
            AnthropicStarburstShape()
                .frame(width: innerSize, height: innerSize)
        } else if id == "codex" || id == "chatgpt-desktop" || provider.lowercased().contains("openai") {
            OpenAIKnotShape()
                .frame(width: innerSize, height: innerSize)
        } else if id == "gemini-cli" || provider.lowercased().contains("google") {
            FourPointSparkShape()
                .frame(width: innerSize, height: innerSize)
        } else if id == "github-copilot" || provider.lowercased().contains("github") {
            CopilotVisorShape()
                .frame(width: innerSize * 1.05, height: innerSize * 0.75)
        } else if id == "kiro" {
            Text("K")
                .font(.system(size: size * 0.56, weight: .heavy, design: .rounded))
        } else if id == "roo-code" {
            Text("R")
                .font(.system(size: size * 0.56, weight: .heavy, design: .rounded))
        } else if id == "aider" {
            Text(">_")
                .font(.system(size: size * 0.44, weight: .bold, design: .monospaced))
        } else if id == "vscode-mcp" {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: size * 0.48, weight: .bold))
        } else if id == "shared-agents" {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: size * 0.50, weight: .semibold))
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * 0.50, weight: .semibold))
        }
    }
}

// MARK: - Provider Emblem Shapes

struct FourPointSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width / 2
        let ry = rect.height / 2
        let inner = CGFloat(0.24)

        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + rx * inner, y: cy - ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + rx * inner, y: cy + ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - rx * inner, y: cy + ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - rx * inner, y: cy - ry * inner))
        path.closeSubpath()
        return path
    }
}

private struct AnthropicStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let outerR = min(rect.width, rect.height) * 0.48
        let rayWidth = max(1.2, outerR * 0.18)
        let rays = 8

        var path = Path()
        for i in 0..<rays {
            let angle = (Double(i) / Double(rays)) * (.pi * 2.0) + (.pi / 8.0)
            let len = (i % 2 == 0) ? outerR : outerR * 0.78
            let rayRect = CGRect(x: -rayWidth / 2, y: 0, width: rayWidth, height: len)
            var t = CGAffineTransform(translationX: cx, y: cy)
            t = t.rotated(by: CGFloat(angle))
            path.addRoundedRect(in: rayRect, cornerSize: CGSize(width: rayWidth / 2, height: rayWidth / 2), transform: t)
        }
        let centerR = rayWidth * 1.15
        path.addEllipse(in: CGRect(x: cx - centerR, y: cy - centerR, width: centerR * 2, height: centerR * 2))
        return path
    }
}

private struct OpenAIKnotShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.25
        let offset = r * 0.95
        var path = Path()
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3.0)
            let px = cx + cos(angle) * offset
            let py = cy + sin(angle) * offset
            let loop = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
            path.addPath(Path(ellipseIn: loop).strokedPath(StrokeStyle(lineWidth: max(1.2, rect.width * 0.11))))
        }
        return path
    }
}

private struct CopilotVisorShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        let outer = CGRect(x: rect.minX, y: rect.minY + h * 0.12, width: w, height: h * 0.76)
        path.addRoundedRect(in: outer, cornerSize: CGSize(width: h * 0.36, height: h * 0.36))
        // Two inner visor cutouts (even-odd look via separate stroked/cutout or solid goggles)
        let eyeW = w * 0.20
        let eyeH = h * 0.26
        let leftEye = CGRect(x: rect.midX - w * 0.26, y: rect.midY - eyeH / 2, width: eyeW, height: eyeH)
        let rightEye = CGRect(x: rect.midX + w * 0.06, y: rect.midY - eyeH / 2, width: eyeW, height: eyeH)
        let strokedOuter = Path(roundedRect: outer, cornerRadius: h * 0.34).strokedPath(StrokeStyle(lineWidth: max(1.4, h * 0.20)))
        var combined = strokedOuter
        combined.addRoundedRect(in: leftEye, cornerSize: CGSize(width: eyeW * 0.4, height: eyeW * 0.4))
        combined.addRoundedRect(in: rightEye, cornerSize: CGSize(width: eyeW * 0.4, height: eyeW * 0.4))
        return combined
    }
}
