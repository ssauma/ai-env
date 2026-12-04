import Foundation

public struct CLIInvocation: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let standardInput: String?
    public let workingDirectory: URL

    public init(
        executable: String,
        arguments: [String],
        standardInput: String? = nil,
        workingDirectory: URL
    ) {
        self.executable = executable
        self.arguments = arguments
        self.standardInput = standardInput
        self.workingDirectory = workingDirectory
    }
}

public struct CLIProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CLIAssessmentError: Error, LocalizedError, Sendable {
    case timedOut(seconds: TimeInterval)
    case nonZeroExit(code: Int32, message: String)
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case let .timedOut(seconds):
            return "CLI assessment timed out after \(Int(seconds))s."
        case let .nonZeroExit(code, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "CLI exited with status \(code)." : "CLI exited (\(code)): \(trimmed)"
        case .emptyOutput:
            return "CLI returned empty output."
        }
    }
}

public typealias CLIProcessExecutor = @Sendable (CLIInvocation, TimeInterval) async throws -> CLIProcessOutput

public final class CLIAssessmentService: Sendable {
    public let homeDirectory: URL
    public let storageDirectory: URL
    public let processExecutor: CLIProcessExecutor

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        storageDirectory: URL? = nil,
        processExecutor: @escaping CLIProcessExecutor = CLIAssessmentService.liveProcessExecutor
    ) {
        self.homeDirectory = homeDirectory
        self.storageDirectory = storageDirectory ?? homeDirectory
            .appendingPathComponent(".ai-env/assessments", isDirectory: true)
        self.processExecutor = processExecutor
    }

    // MARK: - Discovery

    public func detectAvailableCLIs(extraSearchPaths: [String] = []) -> [DetectedCLIAssessor] {
        let fm = FileManager.default
        let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)

        let standardPaths = [
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".gemini/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin"
        ]

        var searchDirs: [String] = []
        for dir in (extraSearchPaths + envPaths + standardPaths) where !dir.isEmpty {
            if !searchDirs.contains(dir) {
                searchDirs.append(dir)
            }
        }

        var found: [DetectedCLIAssessor] = []
        for kind in CLIAssessorKind.allCases {
            var resolvedPath: String?
            for binName in kind.binaryNames {
                for dir in searchDirs {
                    let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                        .appendingPathComponent(binName).path
                    if fm.isExecutableFile(atPath: candidate) {
                        resolvedPath = candidate
                        break
                    }
                }
                if resolvedPath != nil { break }
            }

            if let executablePath = resolvedPath {
                let version = readQuickVersion(executable: executablePath)
                let modelHint: String? = (kind == .ollama) ? detectFirstOllamaModel(executable: executablePath) : nil
                found.append(DetectedCLIAssessor(
                    kind: kind,
                    executablePath: executablePath,
                    version: version,
                    isAvailable: true,
                    modelHint: modelHint
                ))
            }
        }
        return found
    }

    private func readQuickVersion(executable: String) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["--version"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                proc.terminate()
                return "detected"
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            let firstLine = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && !$0.lowercased().hasPrefix("warning:") }
            return firstLine ?? "detected"
        } catch {
            return "detected"
        }
    }

    private func detectFirstOllamaModel(executable: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["list"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                proc.terminate()
                return nil
            }
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let lines = (String(data: data, encoding: .utf8) ?? "")
                .components(separatedBy: .newlines)
                .dropFirst()
            for line in lines {
                let firstCol = line.split(whereSeparator: \.isWhitespace).first.map(String.init)
                if let firstCol, !firstCol.isEmpty {
                    return firstCol
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Invocation & Prompt Construction

    public func buildInvocation(
        for assessor: DetectedCLIAssessor,
        prompt: String,
        workingDirectory: URL
    ) -> CLIInvocation {
        switch assessor.kind {
        case .claudeCode:
            return CLIInvocation(
                executable: assessor.executablePath,
                arguments: [
                    "-p",
                    "--output-format", "text",
                    "--no-session-persistence",
                    "--tools", ""
                ],
                standardInput: prompt,
                workingDirectory: workingDirectory
            )

        case .codex:
            return CLIInvocation(
                executable: assessor.executablePath,
                arguments: [
                    "exec",
                    "--sandbox", "read-only",
                    "--skip-git-repo-check",
                    "--ephemeral",
                    "--color", "never",
                    "-"
                ],
                standardInput: prompt,
                workingDirectory: workingDirectory
            )

        case .antigravity:
            return CLIInvocation(
                executable: assessor.executablePath,
                arguments: [
                    "--print",
                    "--output-format", "text",
                    "--disable-slash-commands",
                    "--mode", "plan",
                    prompt
                ],
                standardInput: nil,
                workingDirectory: workingDirectory
            )

        case .geminiCLI:
            return CLIInvocation(
                executable: assessor.executablePath,
                arguments: ["-p", ""],
                standardInput: prompt,
                workingDirectory: workingDirectory
            )

        case .ollama:
            return CLIInvocation(
                executable: assessor.executablePath,
                arguments: ["run", assessor.modelHint ?? "llama3.2"],
                standardInput: prompt,
                workingDirectory: workingDirectory
            )
        }
    }

    public func buildPrompt(
        focus: AssessmentFocus,
        contextPayload: String,
        customNotes: String = ""
    ) -> String {
        let trimmedNotes = customNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesBlock = trimmedNotes.isEmpty ? "" : "\nAdditional User Request:\n\(trimmedNotes)\n"

        return """
        You are an expert macOS AI developer environment & prompt-engineering auditor.
        Analyze the user's local AI environment snapshot below (secrets have already been redacted).
        Focus mode: \(focus.rawValue) — \(focus.shortDescription)
        \(notesBlock)
        Specifically evaluate:
        1. Security & approval/sandbox policies across providers (e.g., overly permissive `never` / `danger-full-access` / `auto` mismatches).
        2. MCP server conflicts, partial coverage, and broken skill symlinks.
        3. Global instruction files (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, `rules/*`):
           - Identify contradictions, duplicated rules across providers, stale references, verbose/bloated sections wasting context tokens, or missing guardrails.
           - Whenever any instruction file can be improved or streamlined, include a ready-to-apply full replacement markdown draft inside `instructionOptimizations` (keep the user's original intent and language — e.g. Korean/English — while tightening structure and removing redundancy).

        Return ONLY a valid JSON object matching this exact schema (no extra commentary outside JSON):
        ```json
        {
          "overallScore": 82,
          "summary": "Concise executive summary in Korean (or matching instruction language).",
          "categories": [
            { "name": "Security & Permissions", "score": 78, "summary": "..." },
            { "name": "Instructions (CLAUDE.md / AGENTS.md)", "score": 80, "summary": "..." },
            { "name": "MCP & Skills Consistency", "score": 85, "summary": "..." }
          ],
          "findings": [
            {
              "severity": "high",
              "category": "Security",
              "title": "...",
              "detail": "...",
              "affectedPaths": ["~/.codex/config.toml"],
              "recommendation": "..."
            }
          ],
          "instructionOptimizations": [
            {
              "toolId": "codex",
              "itemId": "agents-md",
              "path": "~/.codex/AGENTS.md",
              "rationale": "Why this rewrite reduces token overhead or resolves drift",
              "estimatedTokenDelta": -180,
              "optimizedContent": "# Full optimized markdown file content..."
            }
          ],
          "actionPlan": [
            { "priority": 1, "title": "...", "detail": "..." }
          ]
        }
        ```

        LOCAL ENVIRONMENT PAYLOAD:
        \(contextPayload)
        """
    }

    // MARK: - Execution & Parsing

    public func runAssessment(
        assessor: DetectedCLIAssessor,
        focus: AssessmentFocus,
        scan: ScanResult,
        customNotes: String = "",
        timeoutSeconds: TimeInterval = 120
    ) async -> AssessmentRun {
        let start = Date()
        let inventory = InstructionAnalyzer.analyze(scan: scan, homeDirectory: homeDirectory)
        let contextPayload = InstructionAnalyzer.buildAssessmentContextPayload(
            scan: scan,
            inventory: inventory,
            focus: focus
        )
        let prompt = buildPrompt(focus: focus, contextPayload: contextPayload, customNotes: customNotes)

        // Use an isolated temporary working directory so CLIs do not load unrelated project-local configs
        let scratchWorkDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aienv-cli-work-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratchWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchWorkDir) }

        let invocation = buildInvocation(for: assessor, prompt: prompt, workingDirectory: scratchWorkDir)

        do {
            let output = try await processExecutor(invocation, timeoutSeconds)
            let duration = Date().timeIntervalSince(start)
            guard output.exitCode == 0 else {
                let errMsg = output.stderr.isEmpty ? output.stdout : output.stderr
                let errorReport = AssessmentReport(
                    overallScore: nil,
                    summary: "CLI execution failed.",
                    rawMarkdownFallback: errMsg
                )
                return AssessmentRun(
                    assessorId: assessor.id,
                    assessorName: assessor.name,
                    provider: assessor.provider,
                    focus: focus,
                    durationSeconds: duration,
                    report: errorReport,
                    errorMessage: CLIAssessmentError.nonZeroExit(code: output.exitCode, message: errMsg).localizedDescription
                )
            }

            let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIAssessmentError.emptyOutput
            }

            let report = parseAssessmentOutput(trimmed)
            let run = AssessmentRun(
                assessorId: assessor.id,
                assessorName: assessor.name,
                provider: assessor.provider,
                focus: focus,
                durationSeconds: duration,
                report: report
            )
            try? saveRun(run)
            return run
        } catch {
            let duration = Date().timeIntervalSince(start)
            return AssessmentRun(
                assessorId: assessor.id,
                assessorName: assessor.name,
                provider: assessor.provider,
                focus: focus,
                durationSeconds: duration,
                report: AssessmentReport(overallScore: nil, summary: error.localizedDescription),
                errorMessage: error.localizedDescription
            )
        }
    }

    public func runParallelAssessments(
        assessors: [DetectedCLIAssessor],
        focus: AssessmentFocus,
        scan: ScanResult,
        customNotes: String = "",
        timeoutSeconds: TimeInterval = 120
    ) async -> [AssessmentRun] {
        await withTaskGroup(of: AssessmentRun.self) { group in
            for assessor in assessors {
                group.addTask {
                    await self.runAssessment(
                        assessor: assessor,
                        focus: focus,
                        scan: scan,
                        customNotes: customNotes,
                        timeoutSeconds: timeoutSeconds
                    )
                }
            }

            var runs: [AssessmentRun] = []
            for await run in group {
                runs.append(run)
            }
            return runs.sorted { $0.assessorName < $1.assessorName }
        }
    }

    public func parseAssessmentOutput(_ rawOutput: String) -> AssessmentReport {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let decoder = JSONDecoder()

        if let data = trimmed.data(using: .utf8),
           let direct = try? decoder.decode(AssessmentReport.self, from: data) {
            return direct
        }

        if let fenced = extractFencedJSON(from: trimmed),
           let data = fenced.data(using: .utf8),
           let parsed = try? decoder.decode(AssessmentReport.self, from: data) {
            return parsed
        }

        if let balanced = extractFirstJSONObject(from: trimmed),
           let data = balanced.data(using: .utf8),
           let parsed = try? decoder.decode(AssessmentReport.self, from: data) {
            return parsed
        }

        return AssessmentReport(
            overallScore: nil,
            summary: "CLI returned unstructured markdown output.",
            rawMarkdownFallback: trimmed
        )
    }

    private func extractFencedJSON(from text: String) -> String? {
        let pattern = #"```(?:json)?\s*\n([\s\S]*?)\n```"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let innerRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractFirstJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    // MARK: - Persistence

    public func saveRun(_ run: AssessmentRun) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: run.createdAt)
        let filename = "\(stamp)-\(run.assessorId)-\(run.id.prefix(8)).json"
        let url = storageDirectory.appendingPathComponent(filename)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(run)
        try data.write(to: url, options: .atomic)
    }

    public func listRuns() -> [AssessmentRun] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var runs: [AssessmentRun] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let run = try? decoder.decode(AssessmentRun.self, from: data) {
                runs.append(run)
            }
        }
        return runs.sorted { $0.createdAt > $1.createdAt }
    }

    public func deleteRun(id: String) throws {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let run = try? decoder.decode(AssessmentRun.self, from: data),
               run.id == id {
                try fm.removeItem(at: file)
                return
            }
        }
    }

    // MARK: - Live Process Runner

    public static let liveProcessExecutor: CLIProcessExecutor = { invocation, timeoutSeconds in
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: invocation.executable)
                proc.arguments = invocation.arguments
                proc.currentDirectoryURL = invocation.workingDirectory

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let stdinPipe = Pipe()
                if invocation.standardInput != nil {
                    proc.standardInput = stdinPipe
                } else {
                    proc.standardInput = FileHandle.nullDevice
                }

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                if let input = invocation.standardInput, let inputData = input.data(using: .utf8) {
                    stdinPipe.fileHandleForWriting.write(inputData)
                    try? stdinPipe.fileHandleForWriting.close()
                }

                let group = DispatchGroup()
                final class DataBox: @unchecked Sendable {
                    var data = Data()
                }
                let outBox = DataBox()
                let errBox = DataBox()

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                let deadline = Date().addingTimeInterval(timeoutSeconds)
                var didTimeout = false
                while proc.isRunning {
                    if Date() >= deadline {
                        didTimeout = true
                        proc.terminate()
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.05)
                }

                proc.waitUntilExit()
                _ = group.wait(timeout: .now() + 2.0)

                if didTimeout {
                    continuation.resume(throwing: CLIAssessmentError.timedOut(seconds: timeoutSeconds))
                    return
                }

                let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
                continuation.resume(returning: CLIProcessOutput(
                    exitCode: proc.terminationStatus,
                    stdout: stdout,
                    stderr: stderr
                ))
            }
        }
    }
}
