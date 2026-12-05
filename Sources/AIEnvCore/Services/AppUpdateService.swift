import Foundation

public struct InstalledAppVersionInfo: Sendable, Equatable {
    public let version: String
    public let shortCommit: String
    public let fullCommit: String
    public let repoURL: String
    public let repoSlug: String
    public let bundlePath: String
    public let isInstalledInApplications: Bool

    public init(
        version: String,
        shortCommit: String,
        fullCommit: String,
        repoURL: String,
        repoSlug: String,
        bundlePath: String,
        isInstalledInApplications: Bool
    ) {
        self.version = version
        self.shortCommit = shortCommit
        self.fullCommit = fullCommit
        self.repoURL = repoURL
        self.repoSlug = repoSlug
        self.bundlePath = bundlePath
        self.isInstalledInApplications = isInstalledInApplications
    }
}

public struct UpdateCommitSummary: Identifiable, Sendable, Equatable {
    public var id: String { sha }
    public let sha: String
    public let shortSha: String
    public let message: String
    public let date: String

    public init(sha: String, shortSha: String, message: String, date: String) {
        self.sha = sha
        self.shortSha = shortSha
        self.message = message
        self.date = date
    }
}

public enum AppUpdateState: Sendable, Equatable {
    case upToDate
    case updateAvailable
    case unknown(String)
}

public struct AppUpdateCheckResult: Sendable, Equatable {
    public let installed: InstalledAppVersionInfo
    public let latestFullCommit: String?
    public let latestShortCommit: String?
    public let latestTag: String?
    public let recentCommits: [UpdateCommitSummary]
    public let state: AppUpdateState
    public let checkedAt: Date

    public init(
        installed: InstalledAppVersionInfo,
        latestFullCommit: String?,
        latestShortCommit: String?,
        latestTag: String?,
        recentCommits: [UpdateCommitSummary],
        state: AppUpdateState,
        checkedAt: Date = Date()
    ) {
        self.installed = installed
        self.latestFullCommit = latestFullCommit
        self.latestShortCommit = latestShortCommit
        self.latestTag = latestTag
        self.recentCommits = recentCommits
        self.state = state
        self.checkedAt = checkedAt
    }
}

public enum AppUpdateError: Error, LocalizedError, Sendable {
    case commandFailed(String)
    case stagedBundleInvalid(String)

    public var errorDescription: String? {
        switch self {
        case let .commandFailed(msg):
            return msg
        case let .stagedBundleInvalid(path):
            return "Staged app bundle is incomplete at \(path)."
        }
    }
}

public typealias UpdateShellRunner = @Sendable (_ executable: String, _ arguments: [String], _ workingDirectory: URL?, _ timeoutSeconds: TimeInterval) async throws -> CLIProcessOutput

public final class AppUpdateService: Sendable {
    public static let defaultRepoURL = "https://github.com/ssauma/ai-env.git"
    public static let defaultRepoSlug = "ssauma/ai-env"
    public static let defaultApplicationsTarget = "/Applications/AIEnv.app"

    public let updaterDirectory: URL
    public let shellRunner: UpdateShellRunner

    public init(
        updaterDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ai-env/updater", isDirectory: true),
        shellRunner: @escaping UpdateShellRunner = AppUpdateService.liveShellRunner
    ) {
        self.updaterDirectory = updaterDirectory
        self.shellRunner = shellRunner
    }

    public func currentInstalledInfo(bundle: Bundle = .main) -> InstalledAppVersionInfo {
        let info = bundle.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let shortCommit = (info["AIEnvGitCommit"] as? String) ?? "dev"
        let fullCommit = (info["AIEnvGitFullCommit"] as? String) ?? ""
        let repoURL = (info["AIEnvRepoURL"] as? String) ?? Self.defaultRepoURL
        let repoSlug = (info["AIEnvRepoSlug"] as? String) ?? Self.defaultRepoSlug
        let bundlePath = bundle.bundleURL.standardizedFileURL.path
        let isInstalled = bundlePath == Self.defaultApplicationsTarget || bundlePath.hasPrefix("/Applications/")

        return InstalledAppVersionInfo(
            version: version,
            shortCommit: shortCommit,
            fullCommit: fullCommit,
            repoURL: repoURL,
            repoSlug: repoSlug,
            bundlePath: bundlePath,
            isInstalledInApplications: isInstalled
        )
    }

    public func checkForUpdates(installed: InstalledAppVersionInfo? = nil) async -> AppUpdateCheckResult {
        let current = installed ?? currentInstalledInfo()

        do {
            let lsRemote = try await shellRunner(
                "/usr/bin/git",
                ["ls-remote", current.repoURL, "refs/heads/main"],
                nil,
                20
            )
            guard lsRemote.exitCode == 0 else {
                let err = lsRemote.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return AppUpdateCheckResult(
                    installed: current,
                    latestFullCommit: nil,
                    latestShortCommit: nil,
                    latestTag: nil,
                    recentCommits: [],
                    state: .unknown(err.isEmpty ? "Unable to reach repository \(current.repoURL)" : err)
                )
            }

            let parsedRemoteSHA = parseLsRemoteSHA(lsRemote.stdout)
            guard let latestFull = parsedRemoteSHA else {
                return AppUpdateCheckResult(
                    installed: current,
                    latestFullCommit: nil,
                    latestShortCommit: nil,
                    latestTag: nil,
                    recentCommits: [],
                    state: .unknown("Could not parse remote HEAD commit.")
                )
            }
            let latestShort = String(latestFull.prefix(7))

            let commits = await fetchRecentCommits(repoSlug: current.repoSlug)
            let state: AppUpdateState
            if !current.fullCommit.isEmpty {
                state = (current.fullCommit == latestFull) ? .upToDate : .updateAvailable
            } else if current.shortCommit != "dev" && !current.shortCommit.isEmpty {
                state = latestFull.hasPrefix(current.shortCommit) ? .upToDate : .updateAvailable
            } else {
                state = .updateAvailable
            }

            return AppUpdateCheckResult(
                installed: current,
                latestFullCommit: latestFull,
                latestShortCommit: latestShort,
                latestTag: nil,
                recentCommits: commits,
                state: state
            )
        } catch {
            return AppUpdateCheckResult(
                installed: current,
                latestFullCommit: nil,
                latestShortCommit: nil,
                latestTag: nil,
                recentCommits: [],
                state: .unknown(error.localizedDescription)
            )
        }
    }

    public func parseLsRemoteSHA(_ stdout: String) -> String? {
        for line in stdout.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if let sha = parts.first, sha.count >= 7 {
                return String(sha)
            }
        }
        return nil
    }

    private func fetchRecentCommits(repoSlug: String) async -> [UpdateCommitSummary] {
        guard let ghPath = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return []
        }
        guard let output = try? await shellRunner(
            ghPath,
            ["api", "repos/\(repoSlug)/commits?sha=main&per_page=5"],
            nil,
            15
        ), output.exitCode == 0 else {
            return []
        }

        guard let parsed = try? JSONCodec.parse(output.stdout),
              let arr = parsed.arrayValue else {
            return []
        }

        return arr.compactMap { item -> UpdateCommitSummary? in
            guard let sha = item.value(atKeyPath: "sha")?.stringValue,
                  let msg = item.value(atKeyPath: "commit.message")?.stringValue else {
                return nil
            }
            let firstLine = msg.components(separatedBy: .newlines).first ?? msg
            let date = item.value(atKeyPath: "commit.author.date")?.stringValue ?? ""
            return UpdateCommitSummary(
                sha: sha,
                shortSha: String(sha.prefix(7)),
                message: firstLine,
                date: date
            )
        }
    }

    // MARK: - Stage, Build & Install

    public func stageAndBuildUpdate(
        repoURL: String,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: updaterDirectory, withIntermediateDirectories: true)
        let repoDir = updaterDirectory.appendingPathComponent("repo", isDirectory: true)

        if fm.fileExists(atPath: repoDir.appendingPathComponent(".git").path) {
            progress("Fetching latest main branch...")
            let fetch = try await shellRunner("/usr/bin/git", ["fetch", "origin", "main"], repoDir, 60)
            guard fetch.exitCode == 0 else {
                throw AppUpdateError.commandFailed("git fetch failed: \(fetch.stderr)")
            }
            let reset = try await shellRunner("/usr/bin/git", ["reset", "--hard", "origin/main"], repoDir, 30)
            guard reset.exitCode == 0 else {
                throw AppUpdateError.commandFailed("git reset failed: \(reset.stderr)")
            }
        } else {
            if fm.fileExists(atPath: repoDir.path) {
                try fm.removeItem(at: repoDir)
            }
            progress("Cloning repository into staging directory...")
            let clone = try await shellRunner(
                "/usr/bin/git",
                ["clone", "--depth", "50", "--branch", "main", repoURL, repoDir.path],
                nil,
                90
            )
            guard clone.exitCode == 0 else {
                throw AppUpdateError.commandFailed("git clone failed: \(clone.stderr)")
            }
        }

        progress("Building release AIEnv.app bundle (this may take ~15s)...")
        let build = try await shellRunner(
            "/bin/bash",
            [repoDir.appendingPathComponent("scripts/build-app.sh").path],
            repoDir,
            300
        )
        guard build.exitCode == 0 else {
            let err = build.stderr.isEmpty ? build.stdout : build.stderr
            throw AppUpdateError.commandFailed("Release build failed: \(err)")
        }

        let stagedApp = repoDir.appendingPathComponent("build/AIEnv.app", isDirectory: true)
        let appBinary = stagedApp.appendingPathComponent("Contents/MacOS/AIEnvApp")
        let mcpBinary = stagedApp.appendingPathComponent("Contents/MacOS/ai-env-mcp")
        guard fm.isExecutableFile(atPath: appBinary.path),
              fm.isExecutableFile(atPath: mcpBinary.path) else {
            throw AppUpdateError.stagedBundleInvalid(stagedApp.path)
        }

        return stagedApp
    }

    public func spawnInstallAndRelaunch(stagedAppURL: URL, targetAppPath: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: updaterDirectory, withIntermediateDirectories: true)

        let scriptURL = updaterDirectory.appendingPathComponent("apply-update.sh")
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        STAGED=\(shellQuote(stagedAppURL.path))
        TARGET=\(shellQuote(targetAppPath))

        # Wait briefly for the previous AIEnvApp instance to exit cleanly
        for _ in $(seq 1 30); do
          if ! pgrep -x AIEnvApp >/dev/null 2>&1; then
            break
          fi
          sleep 0.2
        done

        rm -rf "$TARGET"
        cp -R "$STAGED" "$TARGET"
        open "$TARGET"
        """

        try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    // MARK: - Live Shell Runner

    public static let liveShellRunner: UpdateShellRunner = { executable, arguments, workingDirectory, timeoutSeconds in
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.currentDirectoryURL = workingDirectory

                var env = ProcessInfo.processInfo.environment
                let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                env["PATH"] = extraPath + (env["PATH"].map { ":\($0)" } ?? "")
                proc.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe
                proc.standardInput = FileHandle.nullDevice

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let group = DispatchGroup()
                final class DataBox: @unchecked Sendable { var data = Data() }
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
                var timedOut = false
                while proc.isRunning {
                    if Date() >= deadline {
                        timedOut = true
                        proc.terminate()
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.05)
                }

                proc.waitUntilExit()
                _ = group.wait(timeout: .now() + 2.0)

                if timedOut {
                    continuation.resume(throwing: AppUpdateError.commandFailed("Command timed out after \(Int(timeoutSeconds))s"))
                    return
                }

                continuation.resume(returning: CLIProcessOutput(
                    exitCode: proc.terminationStatus,
                    stdout: String(data: outBox.data, encoding: .utf8) ?? "",
                    stderr: String(data: errBox.data, encoding: .utf8) ?? ""
                ))
            }
        }
    }
}
