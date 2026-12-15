import Darwin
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

    /// Combines redacted `stdout` and `stderr` for non-zero exit diagnostics, prioritizing fatal messages when one stream holds only a benign warning.
    public var combinedErrorMessage: String {
        let out = SecretRedactor.redactInlineSecrets(stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let err = SecretRedactor.redactInlineSecrets(stderr).trimmingCharacters(in: .whitespacesAndNewlines)

        if out.isEmpty && err.isEmpty { return "" }
        if out.isEmpty { return err }
        if err.isEmpty { return out }
        if out == err { return out }

        let outFatal = Self.containsFatalErrorIndicator(out)
        let errFatal = Self.containsFatalErrorIndicator(err)
        if outFatal && !errFatal {
            return "\(out)\n[stderr] \(err)"
        }
        return "\(err)\n[stdout] \(out)"
    }

    private static func containsFatalErrorIndicator(_ text: String) -> Bool {
        let lower = text.lowercased()
        let indicators = [
            "failed", "error", "authenticate", "unauthorized",
            "expired", "login", "invalid", "denied",
            "not found", "timed out", "quota", "rate limit"
        ]
        return indicators.contains { lower.contains($0) }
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
        proc.environment = Self.enrichedEnvironment(forExecutable: executable, homeDirectory: homeDirectory)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice
        let sema = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sema.signal() }
        do {
            try proc.run()
            if sema.wait(timeout: .now() + 2.0) == .timedOut {
                proc.terminate()
                _ = sema.wait(timeout: .now() + 0.3)
                return "detected"
            }
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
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
        proc.environment = Self.enrichedEnvironment(forExecutable: executable, homeDirectory: homeDirectory)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        let sema = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sema.signal() }
        do {
            try proc.run()
            if sema.wait(timeout: .now() + 2.0) == .timedOut {
                proc.terminate()
                _ = sema.wait(timeout: .now() + 0.3)
                return nil
            }
            guard proc.terminationStatus == 0 else { return nil }
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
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
                    "--tools", "",
                    "--strict-mcp-config",
                    "--disable-slash-commands"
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
                    "--ignore-rules",
                    "-c", "mcp_servers={}",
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
                arguments: ["-s", "-p", ""],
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
                let errMsg = output.combinedErrorMessage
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
        if let parsed = JSONCodec.decodeFlexible(trimmed, as: AssessmentReport.self) {
            return parsed
        }
        return AssessmentReport(
            overallScore: nil,
            summary: "CLI returned unstructured markdown output.",
            rawMarkdownFallback: trimmed
        )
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

    /// Builds a clean environment for child CLIs launched from a macOS GUI app (preserving Homebrew/user bin paths and stripping `CLAUDECODE`).
    public static func enrichedEnvironment(
        forExecutable executable: String,
        base: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        var env = base
        env.removeValue(forKey: "CLAUDECODE")

        let existing = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let execDir = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        let extraDirs = [
            execDir,
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".gemini/bin").path,
            homeDirectory.appendingPathComponent(".volta/bin").path,
            homeDirectory.appendingPathComponent(".asdf/shims").path,
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]

        var merged: [String] = []
        var seen: Set<String> = []
        for dir in (existing + extraDirs) where !dir.isEmpty {
            if seen.insert(dir).inserted {
                merged.append(dir)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    public static let liveProcessExecutor: CLIProcessExecutor = { invocation, timeoutSeconds in
        try await runProcessAsync(
            executable: invocation.executable,
            arguments: invocation.arguments,
            workingDirectory: invocation.workingDirectory,
            environment: enrichedEnvironment(forExecutable: invocation.executable),
            standardInput: invocation.standardInput,
            timeoutSeconds: timeoutSeconds,
            timeoutError: { CLIAssessmentError.timedOut(seconds: $0) }
        )
    }

    public static func runProcessAsync(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String]? = nil,
        standardInput: String? = nil,
        timeoutSeconds: TimeInterval,
        timeoutError: @escaping @Sendable (TimeInterval) -> Error
    ) async throws -> CLIProcessOutput {
        final class ProcessRunState: @unchecked Sendable {
            private let lock = NSLock()
            var process: Process?
            var continuation: CheckedContinuation<CLIProcessOutput, Error>?
            var didResume = false
            var didTimeout = false
            var didCancel = false
            var timeoutWorkItem: DispatchWorkItem?
            var forceKillWorkItem: DispatchWorkItem?

            func attach(process: Process, continuation: CheckedContinuation<CLIProcessOutput, Error>) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if didCancel || Task.isCancelled {
                    didCancel = true
                    return false
                }
                self.process = process
                self.continuation = continuation
                return true
            }

            func launchIfNotCancelled(_ body: () throws -> Void) -> Error? {
                lock.lock()
                defer { lock.unlock() }
                if didCancel || didResume || Task.isCancelled {
                    didCancel = true
                    return CancellationError()
                }
                do {
                    try body()
                    return nil
                } catch {
                    return error
                }
            }

            func scheduleTimeouts(
                seconds: TimeInterval,
                timeoutError: @escaping @Sendable (TimeInterval) -> Error
            ) {
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    if self.didResume {
                        self.lock.unlock()
                        return
                    }
                    self.didTimeout = true
                    let proc = self.process
                    self.lock.unlock()

                    if let proc, proc.isRunning {
                        proc.terminate()
                        // Fallback if child ignores SIGTERM
                        let forceItem = DispatchWorkItem { [weak self] in
                            guard let self else { return }
                            if let p = self.currentProcess(), p.isRunning {
                                kill(p.processIdentifier, SIGKILL)
                            }
                            self.finish(with: .failure(timeoutError(seconds)))
                        }
                        self.lock.lock()
                        self.forceKillWorkItem = forceItem
                        self.lock.unlock()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0, execute: forceItem)
                    } else {
                        self.finish(with: .failure(timeoutError(seconds)))
                    }
                }
                lock.lock()
                timeoutWorkItem = item
                lock.unlock()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.05, seconds), execute: item)
            }

            func cancel() {
                lock.lock()
                didCancel = true
                let proc = process
                let alreadyResumed = didResume
                lock.unlock()

                if let proc, proc.isRunning {
                    proc.terminate()
                }
                if !alreadyResumed {
                    finish(with: .failure(CancellationError()))
                }
            }

            func currentStatus() -> (didTimeout: Bool, didCancel: Bool) {
                lock.lock()
                defer { lock.unlock() }
                return (didTimeout, didCancel)
            }

            func currentProcess() -> Process? {
                lock.lock()
                defer { lock.unlock() }
                return process
            }

            func finish(with result: Result<CLIProcessOutput, Error>) {
                lock.lock()
                guard !didResume else {
                    lock.unlock()
                    return
                }
                didResume = true
                timeoutWorkItem?.cancel()
                timeoutWorkItem = nil
                forceKillWorkItem?.cancel()
                forceKillWorkItem = nil
                let cont = continuation
                continuation = nil
                process = nil
                lock.unlock()

                cont?.resume(with: result)
            }
        }

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }

        if Task.isCancelled {
            throw CancellationError()
        }

        let state = ProcessRunState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                if let workingDirectory {
                    proc.currentDirectoryURL = workingDirectory
                }
                if let environment {
                    proc.environment = environment
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let stdinPipe: Pipe?
                if standardInput != nil {
                    let pipe = Pipe()
                    _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                    proc.standardInput = pipe
                    stdinPipe = pipe
                } else {
                    proc.standardInput = FileHandle.nullDevice
                    stdinPipe = nil
                }

                guard state.attach(process: proc, continuation: continuation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let ioGroup = DispatchGroup()
                let outBox = DataBox()
                let errBox = DataBox()

                ioGroup.enter()
                ioGroup.enter()

                proc.terminationHandler = { terminatedProc in
                    let exitCode = terminatedProc.terminationStatus
                    ioGroup.notify(queue: .global(qos: .utility)) {
                        let status = state.currentStatus()
                        if status.didCancel {
                            state.finish(with: .failure(CancellationError()))
                        } else if status.didTimeout {
                            state.finish(with: .failure(timeoutError(timeoutSeconds)))
                        } else {
                            let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
                            let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
                            state.finish(with: .success(CLIProcessOutput(
                                exitCode: exitCode,
                                stdout: stdout,
                                stderr: stderr
                            )))
                        }
                    }
                }

                if let launchError = state.launchIfNotCancelled({ try proc.run() }) {
                    ioGroup.leave()
                    ioGroup.leave()
                    state.finish(with: .failure(launchError))
                    return
                }

                DispatchQueue.global(qos: .utility).async {
                    outBox.data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    ioGroup.leave()
                }

                DispatchQueue.global(qos: .utility).async {
                    errBox.data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    ioGroup.leave()
                }

                state.scheduleTimeouts(seconds: timeoutSeconds, timeoutError: timeoutError)

                if let stdinPipe, let input = standardInput, let inputData = input.data(using: .utf8) {
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            try stdinPipe.fileHandleForWriting.write(contentsOf: inputData)
                        } catch {
                            // Process may exit before consuming all stdin; ignore EPIPE without raising Obj-C exception.
                        }
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
    }
}
