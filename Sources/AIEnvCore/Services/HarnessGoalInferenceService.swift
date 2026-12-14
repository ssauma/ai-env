import Foundation

public final class HarnessGoalInferenceService: Sendable {
    public static let maxManifestReadBytes: Int64 = 262_144 // 256 KB

    public init() {}

    public func inferGoalProfile(for project: DiscoveredProject) -> ProjectGoalProfile {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        guard project.directoryExists else {
            return ProjectGoalProfile(
                projectPath: project.path,
                preset: .autoDetected,
                summary: "Project directory '\(project.name)' (currently missing on disk).",
                primaryStacks: [],
                verificationCommands: [],
                priorityGoals: [],
                constraints: ["Restore or remove missing project path before applying harness updates."],
                targetTools: project.detectedToolIds.isEmpty ? ["claude-code", "codex"] : project.detectedToolIds
            )
        }

        var stacks: [String] = []
        var commands: [String] = []
        var priorityGoals: [String] = []
        var constraints: [String] = []
        var summaryParts: [String] = []
        var detectedPreset: ProjectGoalPreset = .autoDetected

        // 1. README.md / README.markdown
        if let readme = readSafeBounded(projectURL.appendingPathComponent("README.md"), root: projectURL)
            ?? readSafeBounded(projectURL.appendingPathComponent("README.markdown"), root: projectURL) {
            let parsedReadme = parseReadme(readme)
            if let summary = parsedReadme.summary, !summary.isEmpty {
                summaryParts.append(summary)
            }
            for cmd in parsedReadme.commands {
                appendUnique(cmd, to: &commands)
            }
        }

        // 2. Package.swift
        if let packageSwift = readSafeBounded(projectURL.appendingPathComponent("Package.swift"), root: projectURL) {
            appendUnique("Swift", to: &stacks)
            let lower = packageSwift.lowercased()
            if lower.contains("swiftui") || lower.contains("appkit") || lower.contains(".macos") {
                appendUnique("macOS", to: &stacks)
                detectedPreset = .macOSSwiftApp
            } else if detectedPreset == .autoDetected {
                detectedPreset = .cliLibrary
            }
            if lower.contains("executabletarget") {
                appendUnique("SwiftPM Executable", to: &stacks)
            }
            appendUnique("swift build", to: &commands)
            appendUnique("swift test", to: &commands)
            appendUnique("Keep Swift targets building cleanly and passing swift test before completion.", to: &priorityGoals)
        }

        // 3. package.json
        if let pkgJSONText = readSafeBounded(projectURL.appendingPathComponent("package.json"), root: projectURL),
           let pkgValue = try? JSONCodec.parse(pkgJSONText, allowJSONC: false) {
            let pm = detectNodePackageManager(in: projectURL, packageJSON: pkgValue)
            let deps = mergedDependencyNames(in: pkgValue)

            if deps.contains("typescript") || PathUtilities.entryExists(at: projectURL.appendingPathComponent("tsconfig.json")) {
                appendUnique("TypeScript", to: &stacks)
            } else {
                appendUnique("JavaScript / Node.js", to: &stacks)
            }

            if deps.contains("next") {
                appendUnique("Next.js", to: &stacks)
                detectedPreset = .typeScriptWeb
            } else if deps.contains("react") {
                appendUnique("React", to: &stacks)
                if detectedPreset == .autoDetected { detectedPreset = .typeScriptWeb }
            } else if deps.contains("vite") {
                appendUnique("Vite", to: &stacks)
                if detectedPreset == .autoDetected { detectedPreset = .typeScriptWeb }
            } else if deps.contains("electron") {
                appendUnique("Electron", to: &stacks)
            }

            if deps.contains("express") || deps.contains("fastify") || deps.contains("@nestjs/core") || deps.contains("hono") {
                appendUnique("Node Backend API", to: &stacks)
                if detectedPreset == .autoDetected { detectedPreset = .backendAPI }
            }

            if let scripts = pkgValue.value(atKeyPath: "scripts")?.objectValue {
                for key in ["build", "typecheck", "lint", "test"] where scripts[key] != nil {
                    let cmd: String
                    switch pm {
                    case "pnpm": cmd = key == "test" ? "pnpm test" : "pnpm \(key)"
                    case "bun": cmd = key == "test" ? "bun test" : "bun run \(key)"
                    case "yarn": cmd = key == "test" ? "yarn test" : "yarn \(key)"
                    default: cmd = key == "test" ? "npm test" : "npm run \(key)"
                    }
                    appendUnique(cmd, to: &commands)
                }
            }

            if summaryParts.isEmpty, let desc = pkgValue.value(atKeyPath: "description")?.stringValue, !desc.isEmpty {
                summaryParts.append(desc)
            }
            appendUnique("Run project lint, typecheck, and test scripts after edits.", to: &priorityGoals)
        }

        // 4. pyproject.toml / requirements.txt
        let pyproject = readSafeBounded(projectURL.appendingPathComponent("pyproject.toml"), root: projectURL)
        let requirements = readSafeBounded(projectURL.appendingPathComponent("requirements.txt"), root: projectURL)
        if pyproject != nil || requirements != nil {
            appendUnique("Python", to: &stacks)
            let combinedPy = ((pyproject ?? "") + "\n" + (requirements ?? "")).lowercased()

            let usesUV = PathUtilities.entryExists(at: projectURL.appendingPathComponent("uv.lock"))
                || combinedPy.contains("[tool.uv]")
            let usesPoetry = PathUtilities.entryExists(at: projectURL.appendingPathComponent("poetry.lock"))
                || combinedPy.contains("[tool.poetry]")
            let runnerPrefix = usesUV ? "uv run " : (usesPoetry ? "poetry run " : "")

            if combinedPy.contains("pytest") {
                appendUnique("\(runnerPrefix)pytest", to: &commands)
            }
            if combinedPy.contains("ruff") {
                appendUnique("\(runnerPrefix)ruff check .", to: &commands)
            }
            if combinedPy.contains("mypy") {
                appendUnique("\(runnerPrefix)mypy .", to: &commands)
            }
            if commands.isEmpty {
                appendUnique("\(runnerPrefix)pytest", to: &commands)
            }

            if combinedPy.contains("torch") || combinedPy.contains("transformers") || combinedPy.contains("scikit-learn") || combinedPy.contains("numpy") {
                appendUnique("Python ML", to: &stacks)
                if detectedPreset == .autoDetected { detectedPreset = .pythonML }
            } else if combinedPy.contains("fastapi") || combinedPy.contains("django") || combinedPy.contains("flask") {
                appendUnique("Python Web/API", to: &stacks)
                if detectedPreset == .autoDetected { detectedPreset = .backendAPI }
            } else if detectedPreset == .autoDetected {
                detectedPreset = .pythonML
            }

            appendUnique("Keep Python tests and static checks green without leaving unpinned side effects.", to: &priorityGoals)
        }

        // 5. Cargo.toml
        if let cargo = readSafeBounded(projectURL.appendingPathComponent("Cargo.toml"), root: projectURL) {
            appendUnique("Rust", to: &stacks)
            let lower = cargo.lowercased()
            if lower.contains("axum") || lower.contains("actix-web") || lower.contains("rocket") {
                if detectedPreset == .autoDetected { detectedPreset = .backendAPI }
            } else if detectedPreset == .autoDetected {
                detectedPreset = .cliLibrary
            }
            appendUnique("cargo check", to: &commands)
            appendUnique("cargo test", to: &commands)
            appendUnique("cargo clippy --all-targets", to: &commands)
            appendUnique("Preserve memory safety and verify changes with cargo test and cargo clippy.", to: &priorityGoals)
        }

        // 6. go.mod
        if let goMod = readSafeBounded(projectURL.appendingPathComponent("go.mod"), root: projectURL) {
            appendUnique("Go", to: &stacks)
            let lower = goMod.lowercased()
            if lower.contains("gin-gonic") || lower.contains("labstack/echo") || lower.contains("fiber") {
                if detectedPreset == .autoDetected { detectedPreset = .backendAPI }
            } else if detectedPreset == .autoDetected {
                detectedPreset = .cliLibrary
            }
            appendUnique("go test ./...", to: &commands)
            appendUnique("go vet ./...", to: &commands)
            appendUnique("Ensure Go packages compile and pass go test ./... and go vet ./...", to: &priorityGoals)
        }

        // 7. Makefile & .github/workflows/*.yml
        if let makefile = readSafeBounded(projectURL.appendingPathComponent("Makefile"), root: projectURL) {
            for target in parseMakefileTargets(makefile) {
                appendUnique("make \(target)", to: &commands)
            }
        }
        for ciCmd in parseGitHubWorkflowCommands(projectURL: projectURL) {
            appendUnique(ciCmd, to: &commands)
        }

        // 8. Existing harness instructions & active tools
        var activeTools = Set(project.detectedToolIds)
        for item in project.items where item.kind == .rules && !item.componentStatus.isError {
            activeTools.insert(item.toolId)
            if item.format != .directory,
               let text = readSafeBounded(item.resolvedURL, root: projectURL) {
                let extracted = extractConstraintsFromMarkdown(text)
                for c in extracted {
                    appendUnique(c, to: &constraints)
                }
            }
        }

        // Default safety constraints when none extracted
        if constraints.isEmpty {
            constraints = [
                "Never commit hardcoded API keys, tokens, or credentials; use environment variables.",
                "Run project verification commands after changes and report real results."
            ]
        }

        if priorityGoals.isEmpty {
            priorityGoals = [
                "Maintain clean, reliable builds and accurate verification coverage."
            ]
        }

        let summaryText: String
        if let first = summaryParts.first, !first.isEmpty {
            summaryText = SecretRedactor.redactInlineSecrets(first)
        } else if !stacks.isEmpty {
            summaryText = "\(project.name) (\(stacks.joined(separator: ", "))) project."
        } else {
            summaryText = "\(project.name) software project."
        }

        let resolvedTools = activeTools.isEmpty ? ["claude-code", "codex"] : activeTools.sorted()

        return ProjectGoalProfile(
            projectPath: project.path,
            preset: detectedPreset,
            summary: summaryText,
            primaryStacks: stacks,
            verificationCommands: commands.map { SecretRedactor.redactInlineSecrets($0) },
            priorityGoals: priorityGoals.map { SecretRedactor.redactInlineSecrets($0) },
            constraints: constraints.map { SecretRedactor.redactInlineSecrets($0) },
            targetTools: resolvedTools,
            preferSharedInstructions: resolvedTools.count >= 2
        )
    }

    // MARK: - Helpers

    private func readSafeBounded(_ url: URL, root: URL) -> String? {
        guard PathUtilities.entryExists(at: url) else { return nil }
        let sym = PathUtilities.inspectSymlink(at: url)
        if sym.isSymlink && sym.isBroken { return nil }
        let resolved = sym.isSymlink ? url.resolvingSymlinksInPath() : url
        guard PathUtilities.isWithinDirectory(resolved, root: root) else { return nil }
        return try? PathUtilities.safeReadString(at: url, maxBytes: Self.maxManifestReadBytes)
    }

    private func parseReadme(_ text: String) -> (summary: String?, commands: [String]) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var inCodeBlock = false
        var summaryParagraph: [String] = []
        var commands: [String] = []

        let interestingPrefixes = [
            "swift test", "swift build",
            "npm test", "npm run ", "pnpm ", "bun ", "yarn ",
            "pytest", "uv run", "poetry run", "ruff ", "mypy ",
            "cargo test", "cargo check", "cargo clippy", "cargo build",
            "go test", "go vet", "go build", "make "
        ]

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock {
                let cleaned = trimmed.hasPrefix("$ ") ? String(trimmed.dropFirst(2)) : trimmed
                if interestingPrefixes.contains(where: { cleaned.hasPrefix($0) }) && cleaned.count <= 100 {
                    appendUnique(cleaned, to: &commands)
                }
                continue
            }

            if trimmed.isEmpty {
                if !summaryParagraph.isEmpty {
                    break
                }
                continue
            }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix("![") || trimmed.hasPrefix("[![") || trimmed.hasPrefix("<") {
                continue
            }
            summaryParagraph.append(trimmed)
            if summaryParagraph.joined(separator: " ").count >= 240 {
                break
            }
        }

        let summary = summaryParagraph.isEmpty ? nil : String(summaryParagraph.joined(separator: " ").prefix(280))
        return (summary, commands)
    }

    private func detectNodePackageManager(in projectURL: URL, packageJSON: ConfigValue) -> String {
        if let pmField = packageJSON.value(atKeyPath: "packageManager")?.stringValue?.lowercased() {
            if pmField.hasPrefix("pnpm") { return "pnpm" }
            if pmField.hasPrefix("bun") { return "bun" }
            if pmField.hasPrefix("yarn") { return "yarn" }
        }
        if PathUtilities.entryExists(at: projectURL.appendingPathComponent("pnpm-lock.yaml")) { return "pnpm" }
        if PathUtilities.entryExists(at: projectURL.appendingPathComponent("bun.lockb"))
            || PathUtilities.entryExists(at: projectURL.appendingPathComponent("bun.lock")) { return "bun" }
        if PathUtilities.entryExists(at: projectURL.appendingPathComponent("yarn.lock")) { return "yarn" }
        return "npm"
    }

    private func mergedDependencyNames(in packageJSON: ConfigValue) -> Set<String> {
        var names: Set<String> = []
        for section in ["dependencies", "devDependencies", "peerDependencies"] {
            if let dict = packageJSON.value(atKeyPath: section)?.objectValue {
                names.formUnion(dict.keys)
            }
        }
        return names
    }

    private func parseMakefileTargets(_ text: String) -> [String] {
        let wanted = Set(["test", "build", "lint", "check", "verify", "typecheck"])
        var found: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("."),
                  let colonIdx = trimmed.firstIndex(of: ":") else {
                continue
            }
            let target = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            if wanted.contains(target) {
                appendUnique(target, to: &found)
            }
        }
        return found
    }

    private func parseGitHubWorkflowCommands(projectURL: URL) -> [String] {
        let workflowsDir = projectURL.appendingPathComponent(".github/workflows", isDirectory: true)
        guard PathUtilities.isDirectory(at: workflowsDir),
              PathUtilities.isWithinDirectory(workflowsDir.resolvingSymlinksInPath(), root: projectURL),
              let files = try? FileManager.default.contentsOfDirectory(atPath: workflowsDir.path) else {
            return []
        }

        var commands: [String] = []
        let prefixes = [
            "swift test", "swift build",
            "npm test", "npm run ", "pnpm ", "bun ", "yarn ",
            "pytest", "ruff ", "mypy ",
            "cargo test", "cargo check", "cargo clippy",
            "go test", "go vet", "make "
        ]

        for name in files.sorted() where name.hasSuffix(".yml") || name.hasSuffix(".yaml") {
            let fileURL = workflowsDir.appendingPathComponent(name)
            guard let yaml = readSafeBounded(fileURL, root: projectURL) else { continue }
            for raw in yaml.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("run:") {
                    let cmd = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                    if prefixes.contains(where: { cmd.hasPrefix($0) }) && cmd.count <= 100 {
                        appendUnique(cmd, to: &commands)
                    }
                } else if prefixes.contains(where: { trimmed.hasPrefix($0) }) && trimmed.count <= 100 {
                    appendUnique(trimmed, to: &commands)
                }
            }
        }
        return commands
    }

    private func extractConstraintsFromMarkdown(_ text: String) -> [String] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var inGoalBlock = false
        var inConstraintsSection = false
        var results: [String] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("AIENV:GOAL-HARNESS:START") {
                inGoalBlock = true
                continue
            }
            if trimmed.contains("AIENV:GOAL-HARNESS:END") {
                inGoalBlock = false
                continue
            }
            if inGoalBlock { continue }

            if trimmed.hasPrefix("#") {
                let lowerHeading = trimmed.lowercased()
                inConstraintsSection = lowerHeading.contains("constraint")
                    || lowerHeading.contains("rule")
                    || lowerHeading.contains("safety")
                    || lowerHeading.contains("guardrail")
                continue
            }

            if inConstraintsSection && (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")) {
                let item = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if item.count >= 8 && item.count <= 200 {
                    appendUnique(item, to: &results)
                }
            }
        }
        return Array(results.prefix(8))
    }

    private func appendUnique(_ value: String, to array: inout [String]) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !array.contains(trimmed) else { return }
        array.append(trimmed)
    }
}
