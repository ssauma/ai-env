import Foundation

public final class HarnessImprovementService: Sendable {
    public static let goalStartMarker = "<!-- AIENV:GOAL-HARNESS:START -->"
    public static let goalEndMarker = "<!-- AIENV:GOAL-HARNESS:END -->"

    public let homeDirectory: URL
    public let rollbackRootDirectory: URL

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        rollbackRootDirectory: URL? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.rollbackRootDirectory = rollbackRootDirectory ?? homeDirectory
            .appendingPathComponent(".ai-env/project-backups", isDirectory: true)
    }

    // MARK: - Plan Generation

    public func generatePlan(
        project: DiscoveredProject,
        assessment: ProjectHarnessAssessment,
        goalProfile: ProjectGoalProfile,
        userScan: ScanResult
    ) -> HarnessImprovementPlan {
        let projectURL = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        guard project.directoryExists else {
            return HarnessImprovementPlan(
                projectPath: project.path,
                projectName: project.name,
                projectURL: projectURL,
                goalProfile: goalProfile,
                actions: [],
                notes: ["Project directory does not exist on disk."]
            )
        }

        // Accumulate candidate transforms per unique targetRelativePath (max 1 action per path)
        struct PendingFileEdit {
            let titleParts: [String]
            let rationaleParts: [String]
            let category: HarnessAssessmentCategory
            let operation: HarnessImprovementOperation
            let format: ConfigFormat
            let allowJSONC: Bool
            let originalRawText: String
            let transforms: [HarnessApplyTransform]
        }

        var pendingEditsByPath: [String: PendingFileEdit] = [:]
        var orderedPaths: [String] = []
        var notes: [String] = []

        func addEdit(
            relativePath: String,
            title: String,
            rationale: String,
            category: HarnessAssessmentCategory,
            operation: HarnessImprovementOperation,
            format: ConfigFormat,
            allowJSONC: Bool,
            originalRawText: String,
            transform: HarnessApplyTransform
        ) {
            if var existing = pendingEditsByPath[relativePath] {
                var titles = existing.titleParts
                if !titles.contains(title) { titles.append(title) }
                var rationales = existing.rationaleParts
                if !rationales.contains(rationale) { rationales.append(rationale) }
                var transforms = existing.transforms
                transforms.append(transform)
                existing = PendingFileEdit(
                    titleParts: titles,
                    rationaleParts: rationales,
                    category: existing.category == .security || category != .security ? existing.category : category,
                    operation: existing.operation,
                    format: existing.format,
                    allowJSONC: existing.allowJSONC && allowJSONC,
                    originalRawText: existing.originalRawText,
                    transforms: transforms
                )
                pendingEditsByPath[relativePath] = existing
            } else {
                orderedPaths.append(relativePath)
                pendingEditsByPath[relativePath] = PendingFileEdit(
                    titleParts: [title],
                    rationaleParts: [rationale],
                    category: category,
                    operation: operation,
                    format: format,
                    allowJSONC: allowJSONC,
                    originalRawText: originalRawText,
                    transforms: [transform]
                )
            }
        }

        // 1. Broken symlinks inside projectURL
        for finding in assessment.findings {
            if case let .removeBrokenSymlink(rawSymPath) = finding.autoFixKind {
                let symURL = URL(fileURLWithPath: rawSymPath)
                if let rel = relativePath(of: symURL, within: projectURL),
                   PathUtilities.isWithinDirectory(symURL.deletingLastPathComponent(), root: projectURL) {
                    let sym = PathUtilities.inspectSymlink(at: symURL)
                    if sym.isSymlink && sym.isBroken {
                        addEdit(
                            relativePath: rel,
                            title: "Remove broken symlink \(rel)",
                            rationale: finding.message,
                            category: .integrity,
                            operation: .removeBrokenSymlink,
                            format: .text,
                            allowJSONC: false,
                            originalRawText: "Broken symlink -> \(sym.target ?? "unknown")",
                            transform: .removeBrokenSymlink
                        )
                    }
                }
            }
        }

        // 2. Structured config fixes: JSONC cleanup, secret placeholder replacement, Codex security tightening
        for item in project.items where item.format == .json || item.format == .toml {
            if item.symlinkInfo.isSymlink { continue }
            guard PathUtilities.isWithinDirectory(item.resolvedURL, root: projectURL) else { continue }
            guard let rawText = try? PathUtilities.safeReadString(at: item.resolvedURL) else { continue }

            var parsed: ConfigValue? = item.parsedValue

            // 2a. JSONC -> strict JSON when strict JSON failed but JSONC succeeds
            if item.format == .json && !item.allowJSONC && item.parseError != nil,
               let jsoncParsed = try? JSONCodec.parse(rawText, allowJSONC: true) {
                parsed = jsoncParsed
                addEdit(
                    relativePath: item.relativePath,
                    title: "Convert JSONC to strict JSON (\(item.relativePath))",
                    rationale: "Strict JSON parser rejected comments or trailing commas in \(item.relativePath).",
                    category: .integrity,
                    operation: .updateFile,
                    format: .json,
                    allowJSONC: false,
                    originalRawText: rawText,
                    transform: .convertJSONCToStrictJSON
                )
            }

            // 2b. Secret remediation via ${ENV_VAR} placeholders
            if let tree = parsed ?? (item.format == .json ? (try? JSONCodec.parse(rawText, allowJSONC: true)) : (try? TOMLCodec.parse(rawText))) {
                let (_, redactedPaths) = SecretRedactor.redact(tree)
                if !redactedPaths.isEmpty {
                    var replacements: [String: String] = [:]
                    for kp in redactedPaths {
                        if let val = value(in: tree, atTokenPath: kp)?.stringValue,
                           !SecretRedactor.isPlaceholderOrEnvReference(val) {
                            replacements[kp] = "${\(suggestedEnvVarName(forKeyPath: kp))}"
                        }
                    }
                    if !replacements.isEmpty {
                        addEdit(
                            relativePath: item.relativePath,
                            title: "Replace hardcoded secrets with env placeholders in \(item.relativePath)",
                            rationale: "Replaces literal secrets with ${ENV_VAR} references while keeping structure intact.",
                            category: .security,
                            operation: .updateFile,
                            format: item.format,
                            allowJSONC: item.allowJSONC,
                            originalRawText: rawText,
                            transform: .redactStructuredSecrets(replacements: replacements)
                        )
                    }
                }
            }

            // 2c. Codex security alignment in .codex/config.toml
            if item.relativePath == ".codex/config.toml", let tomlTree = parsed {
                var topLevelUpdates: [String: ConfigValue] = [:]
                let needsStrict = goalProfile.preset == .strictSecurity
                    || assessment.findings.contains { $0.category == .security && $0.targetRelativePath == ".codex/config.toml" }
                if needsStrict {
                    if tomlTree.value(atKeyPath: "approval_policy")?.stringValue?.lowercased() == "never" {
                        topLevelUpdates["approval_policy"] = .string("on-request")
                    }
                    if tomlTree.value(atKeyPath: "sandbox_mode")?.stringValue?.lowercased() == "danger-full-access" {
                        topLevelUpdates["sandbox_mode"] = .string("workspace-write")
                    }
                }
                if !topLevelUpdates.isEmpty {
                    addEdit(
                        relativePath: item.relativePath,
                        title: "Harden Codex approval and sandbox policy",
                        rationale: "Replaces permissive approval_policy/sandbox_mode values while preserving comments and other TOML tables.",
                        category: .security,
                        operation: .updateFile,
                        format: .toml,
                        allowJSONC: false,
                        originalRawText: rawText,
                        transform: .updateTOMLSettings(topLevel: topLevelUpdates, tables: [:])
                    )
                }
            }
        }

        // 3. Goal-aligned instruction file updates (non-destructive merge)
        let instructionTargets = resolveInstructionTargets(project: project, projectURL: projectURL, goalProfile: goalProfile, userScan: userScan)
        for target in instructionTargets {
            let fileURL = projectURL.appendingPathComponent(target.relativePath)
            let sym = PathUtilities.inspectSymlink(at: fileURL)
            if sym.isSymlink {
                notes.append("Skipped instruction update for symlinked file '\(target.relativePath)'.")
                continue
            }
            guard PathUtilities.isWithinDirectory(fileURL, root: projectURL) else { continue }

            let exists = PathUtilities.entryExists(at: fileURL)
            let existingText: String
            if exists {
                guard let text = try? PathUtilities.safeReadString(at: fileURL) else { continue }
                existingText = text
            } else {
                existingText = ""
            }

            let goalBlock = buildGoalMarkdownBlock(
                projectName: project.name,
                goalProfile: goalProfile,
                includeSharedReference: target.includeSharedReference
            )
            let merged = mergeInstructionMarkdown(
                existing: existingText,
                goalBlock: goalBlock,
                projectName: project.name,
                includeSharedReference: target.includeSharedReference
            )

            if merged != existingText {
                addEdit(
                    relativePath: target.relativePath,
                    title: exists ? "Align \(target.relativePath) with project goals" : "Create \(target.relativePath) for project goals",
                    rationale: "Embeds project summary, stack, verification commands, and constraints inside delimited AIENV markers without altering user-authored sections.",
                    category: .goalAlignment,
                    operation: exists ? .updateFile : .createFile,
                    format: .markdown,
                    allowJSONC: false,
                    originalRawText: existingText,
                    transform: .writeInstructionMarkdown(content: merged)
                )
            }
        }

        // 4. .gitignore hygiene when .git exists
        let gitDir = projectURL.appendingPathComponent(".git")
        if PathUtilities.entryExists(at: gitDir) {
            let gitIgnoreURL = projectURL.appendingPathComponent(".gitignore")
            let sym = PathUtilities.inspectSymlink(at: gitIgnoreURL)
            if !sym.isSymlink && PathUtilities.isWithinDirectory(gitIgnoreURL, root: projectURL) {
                let exists = PathUtilities.entryExists(at: gitIgnoreURL)
                let existingGitIgnore = exists ? ((try? PathUtilities.safeReadString(at: gitIgnoreURL)) ?? "") : ""
                let existingLines = Set(
                    existingGitIgnore
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                )

                let desiredEntries = [".claude/settings.local.json", "CLAUDE.local.md", ".env"]
                let missingEntries = desiredEntries.filter { !existingLines.contains($0) }
                if !missingEntries.isEmpty {
                    addEdit(
                        relativePath: ".gitignore",
                        title: exists ? "Add local AI harness ignores to .gitignore" : "Create .gitignore for local AI harness files",
                        rationale: "Prevents local developer overrides and .env files from being committed.",
                        category: .security,
                        operation: exists ? .appendLines : .createFile,
                        format: .text,
                        allowJSONC: false,
                        originalRawText: existingGitIgnore,
                        transform: .appendGitIgnoreLines(missingEntries)
                    )
                }
            }
        }

        // Materialize exactly one HarnessImprovementAction per unique relativePath
        var actions: [HarnessImprovementAction] = []
        for relPath in orderedPaths {
            guard let pending = pendingEditsByPath[relPath] else { continue }
            let targetURL = projectURL.appendingPathComponent(relPath)
            let combinedTransform: HarnessApplyTransform = pending.transforms.count == 1
                ? pending.transforms[0]
                : .chained(pending.transforms)

            let title = pending.titleParts.joined(separator: " + ")
            let rationale = pending.rationaleParts.joined(separator: " ")

            if pending.operation == .removeBrokenSymlink {
                let action = HarnessImprovementAction(
                    title: title,
                    rationale: rationale,
                    category: pending.category,
                    targetRelativePath: relPath,
                    targetURL: targetURL,
                    operation: .removeBrokenSymlink,
                    previewOriginal: pending.originalRawText,
                    previewModified: "",
                    validationResult: .valid,
                    applyTransform: combinedTransform
                )
                actions.append(action)
                continue
            }

            let modifiedText: String
            let validation: SyntaxValidationResult
            do {
                modifiedText = try applyTransformToText(
                    combinedTransform,
                    originalText: pending.originalRawText,
                    format: pending.format,
                    allowJSONC: pending.allowJSONC
                )
                validation = validateSyntax(
                    text: modifiedText,
                    format: pending.format,
                    allowJSONC: pending.allowJSONC
                )
            } catch {
                modifiedText = pending.originalRawText
                validation = SyntaxValidationResult(isValid: false, message: error.localizedDescription)
            }

            // Two-track preview: always scrub raw secret values before exposing previews or computing diffs
            let previewOriginal = scrubForPreview(
                pending.originalRawText,
                format: pending.format,
                allowJSONC: pending.allowJSONC
            )
            let previewModified = scrubForPreview(
                modifiedText,
                format: pending.format,
                allowJSONC: pending.allowJSONC
            )

            actions.append(HarnessImprovementAction(
                title: title,
                rationale: rationale,
                category: pending.category,
                targetRelativePath: relPath,
                targetURL: targetURL,
                operation: pending.operation,
                previewOriginal: previewOriginal,
                previewModified: previewModified,
                validationResult: validation,
                applyTransform: combinedTransform
            ))
        }

        return HarnessImprovementPlan(
            projectPath: project.path,
            projectName: project.name,
            projectURL: projectURL,
            goalProfile: goalProfile,
            generatedAt: Date(),
            actions: actions,
            notes: notes
        )
    }

    // MARK: - Validation

    public func validatePlan(_ plan: HarnessImprovementPlan, selectedActionIds: Set<String>) -> [String] {
        let selected = plan.actions.filter { selectedActionIds.contains($0.id) }
        guard !selected.isEmpty else {
            return ["No improvement actions are selected."]
        }

        var errors: [String] = []
        let projectURL = plan.projectURL.standardizedFileURL
        guard PathUtilities.isDirectory(at: projectURL) else {
            return ["Project directory does not exist: \(projectURL.path)"]
        }

        var seenRelPaths: Set<String> = []
        for action in selected {
            let rel = action.targetRelativePath
            if rel.isEmpty || rel.hasPrefix("/") {
                errors.append("Invalid target relative path '\(rel)'.")
                continue
            }
            let components = rel.split(separator: "/").map(String.init)
            if components.contains("..") {
                errors.append("Path traversal '..' is not allowed in '\(rel)'.")
                continue
            }
            if !seenRelPaths.insert(rel).inserted {
                errors.append("Duplicate action targeting '\(rel)'.")
                continue
            }

            let sym = PathUtilities.inspectSymlink(at: action.targetURL)
            if action.operation == .removeBrokenSymlink {
                guard PathUtilities.isWithinDirectory(action.targetURL.deletingLastPathComponent(), root: projectURL) else {
                    errors.append("Target '\(rel)' escapes project directory '\(projectURL.path)'.")
                    continue
                }
                if !(sym.isSymlink && sym.isBroken) {
                    errors.append("Target '\(rel)' is not a broken symlink.")
                }
                continue
            }

            guard PathUtilities.isWithinDirectory(action.targetURL, root: projectURL) else {
                errors.append("Target '\(rel)' escapes project directory '\(projectURL.path)'.")
                continue
            }

            if sym.isSymlink {
                errors.append("Refusing to write through symlink at '\(rel)'.")
                continue
            }

            let format = inferFormat(forRelativePath: rel)
            let allowJSONC = allowsJSONC(forRelativePath: rel)

            let originalText: String
            if PathUtilities.entryExists(at: action.targetURL) {
                do {
                    originalText = try PathUtilities.safeReadString(at: action.targetURL)
                } catch {
                    errors.append("Cannot read '\(rel)': \(error.localizedDescription)")
                    continue
                }
            } else {
                originalText = ""
            }

            let outputText: String
            do {
                outputText = try applyTransformToText(
                    action.applyTransform,
                    originalText: originalText,
                    format: format,
                    allowJSONC: allowJSONC
                )
            } catch {
                errors.append("Transform failed for '\(rel)': \(error.localizedDescription)")
                continue
            }

            if countOccurrences(of: SecretRedactor.redactedPlaceholder, in: outputText)
                > countOccurrences(of: SecretRedactor.redactedPlaceholder, in: originalText) {
                errors.append("Refusing to write '<REDACTED>' placeholder into '\(rel)'.")
            }

            let syntax = validateSyntax(text: outputText, format: format, allowJSONC: allowJSONC)
            if !syntax.isValid {
                let lineInfo = syntax.line.map { "line \($0): " } ?? ""
                errors.append("Invalid \(format.rawValue.uppercased()) syntax in '\(rel)' (\(lineInfo)\(syntax.message ?? "syntax error")).")
            }

            let newFindings = SecretRedactor.detectSecretFindings(in: outputText, path: rel, format: format)
            if transformIncludesSecretRemediation(action.applyTransform) {
                if !newFindings.isEmpty {
                    errors.append("Secret remediation in '\(rel)' still leaves \(newFindings.count) secret finding(s).")
                }
            } else {
                let oldFindings = originalText.isEmpty ? [] : SecretRedactor.detectSecretFindings(in: originalText, path: rel, format: format)
                let oldSignatures = Set(oldFindings.map { "\($0.keyOrPattern)::\($0.maskedPreview)" })
                let introduced = newFindings.filter { !oldSignatures.contains("\($0.keyOrPattern)::\($0.maskedPreview)") }
                if !introduced.isEmpty {
                    errors.append("Action for '\(rel)' introduces \(introduced.count) raw secret finding(s).")
                }
            }
        }

        return errors
    }

    // MARK: - Atomic Apply & Auto-Rollback

    public func applyPlan(_ plan: HarnessImprovementPlan, selectedActionIds: Set<String>) throws -> HarnessApplyResult {
        let selected = plan.actions.filter { selectedActionIds.contains($0.id) }
        guard !selected.isEmpty else {
            throw HarnessImprovementError.noActionsSelected
        }

        let validationErrors = validatePlan(plan, selectedActionIds: selectedActionIds)
        guard validationErrors.isEmpty else {
            throw HarnessImprovementError.validationFailed(validationErrors)
        }

        let fm = FileManager.default
        let batchId = makeBatchId(projectName: plan.projectName)
        let batchDir = rollbackRootDirectory.appendingPathComponent(batchId, isDirectory: true)
        let blobsDir = batchDir.appendingPathComponent("blobs", isDirectory: true)
        try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        for secureDir in [rollbackRootDirectory, batchDir, blobsDir] {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: secureDir.path)
        }

        var rollbackEntries: [HarnessRollbackEntry] = []
        var capturedPaths: Set<String> = []
        var computedOutputs: [(action: HarnessImprovementAction, entry: HarnessRollbackEntry, outputData: Data?)] = []

        do {
            for (idx, action) in selected.enumerated() {
                guard capturedPaths.insert(action.targetRelativePath).inserted else {
                    continue
                }

                let sym = PathUtilities.inspectSymlink(at: action.targetURL)
                let exists = PathUtilities.entryExists(at: action.targetURL)

                let entry: HarnessRollbackEntry
                if sym.isSymlink {
                    var blobName: String?
                    if !sym.isBroken, let raw = try? PathUtilities.safeReadData(at: action.targetURL) {
                        let name = "entry-\(idx).bin"
                        try PathUtilities.atomicWrite(data: raw, to: blobsDir.appendingPathComponent(name), followSymlinks: false)
                        blobName = name
                    }
                    entry = HarnessRollbackEntry(
                        relativePath: action.targetRelativePath,
                        targetPath: action.targetURL.path,
                        existed: true,
                        wasSymlink: true,
                        symlinkTarget: sym.target,
                        backupBlobName: blobName
                    )
                } else if exists {
                    let raw = try PathUtilities.safeReadData(at: action.targetURL)
                    let name = "entry-\(idx).bin"
                    try PathUtilities.atomicWrite(data: raw, to: blobsDir.appendingPathComponent(name), followSymlinks: false)
                    entry = HarnessRollbackEntry(
                        relativePath: action.targetRelativePath,
                        targetPath: action.targetURL.path,
                        existed: true,
                        wasSymlink: false,
                        symlinkTarget: nil,
                        backupBlobName: name
                    )
                } else {
                    entry = HarnessRollbackEntry(
                        relativePath: action.targetRelativePath,
                        targetPath: action.targetURL.path,
                        existed: false,
                        wasSymlink: false,
                        symlinkTarget: nil,
                        backupBlobName: nil
                    )
                }
                rollbackEntries.append(entry)

                if action.operation == .removeBrokenSymlink {
                    computedOutputs.append((action, entry, nil))
                } else {
                    let originalText: String
                    if exists && !sym.isSymlink {
                        originalText = try PathUtilities.safeReadString(at: action.targetURL)
                    } else {
                        originalText = ""
                    }
                    let format = inferFormat(forRelativePath: action.targetRelativePath)
                    let allowJSONC = allowsJSONC(forRelativePath: action.targetRelativePath)
                    let outText = try applyTransformToText(
                        action.applyTransform,
                        originalText: originalText,
                        format: format,
                        allowJSONC: allowJSONC
                    )
                    guard let outData = outText.data(using: .utf8) else {
                        throw ConfigCodecError.invalidUTF8
                    }
                    computedOutputs.append((action, entry, outData))
                }
            }

            let batch = HarnessRollbackBatch(
                id: batchId,
                projectPath: plan.projectPath,
                projectName: plan.projectName,
                createdAt: Date(),
                batchDirectoryPath: batchDir.path,
                entries: rollbackEntries
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let manifestData = try encoder.encode(batch)
            try PathUtilities.atomicWrite(
                data: manifestData,
                to: batchDir.appendingPathComponent("manifest.json"),
                followSymlinks: false
            )

            // Apply each item; auto-rollback applied items if any fails mid-batch
            var appliedEntries: [HarnessRollbackEntry] = []
            var appliedIds: [String] = []
            var appliedPaths: [String] = []

            for item in computedOutputs {
                let action = item.action
                let entry = item.entry
                do {
                    if action.operation == .removeBrokenSymlink {
                        try fm.removeItem(at: action.targetURL)
                    } else if let data = item.outputData {
                        try PathUtilities.atomicWrite(data: data, to: action.targetURL, followSymlinks: false)
                    }
                    appliedEntries.append(entry)
                    appliedIds.append(action.id)
                    appliedPaths.append(action.targetRelativePath)
                } catch let applyError {
                    let partialBatch = HarnessRollbackBatch(
                        id: batch.id,
                        projectPath: batch.projectPath,
                        projectName: batch.projectName,
                        createdAt: batch.createdAt,
                        batchDirectoryPath: batch.batchDirectoryPath,
                        entries: Array(appliedEntries.reversed())
                    )
                    do {
                        let restoredCount = try rollback(partialBatch)
                        throw HarnessImprovementError.applyFailedAndRolledBack(
                            underlyingMessage: applyError.localizedDescription,
                            rolledBackCount: restoredCount
                        )
                    } catch let rbErr as HarnessImprovementError {
                        throw rbErr
                    } catch let rbOtherError {
                        throw HarnessImprovementError.applyFailedWithRollbackFailure(
                            underlyingMessage: applyError.localizedDescription,
                            rollbackMessage: rbOtherError.localizedDescription
                        )
                    }
                }
            }

            return HarnessApplyResult(
                batch: batch,
                appliedActionIds: appliedIds,
                appliedRelativePaths: appliedPaths,
                summary: "Applied \(appliedIds.count) improvement(s) to \(plan.projectName) with rollback backup '\(batchId)'."
            )
        } catch let improvementErr as HarnessImprovementError {
            throw improvementErr
        } catch {
            try? fm.removeItem(at: batchDir)
            throw error
        }
    }

    public func listRollbackBatches(for projectPath: String? = nil) -> [HarnessRollbackBatch] {
        let fm = FileManager.default
        guard PathUtilities.isDirectory(at: rollbackRootDirectory),
              let dirs = try? fm.contentsOfDirectory(
                at: rollbackRootDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let normalizedFilter = projectPath.map {
            PathUtilities.expandTilde($0, homeDirectory: homeDirectory).standardizedFileURL.path
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var batches: [HarnessRollbackBatch] = []
        for dir in dirs {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? PathUtilities.safeReadData(at: manifestURL),
                  let batch = try? decoder.decode(HarnessRollbackBatch.self, from: data) else {
                continue
            }
            if let normalizedFilter {
                let batchStd = PathUtilities.expandTilde(batch.projectPath, homeDirectory: homeDirectory).standardizedFileURL.path
                if batchStd != normalizedFilter {
                    continue
                }
            }
            batches.append(batch)
        }

        return batches.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func rollback(_ batch: HarnessRollbackBatch) throws -> Int {
        let fm = FileManager.default
        let projectURL = URL(fileURLWithPath: batch.projectPath, isDirectory: true).standardizedFileURL
        let batchDir = URL(fileURLWithPath: batch.batchDirectoryPath, isDirectory: true)
        let blobsDir = batchDir.appendingPathComponent("blobs", isDirectory: true)

        var restored = 0
        for entry in batch.entries {
            let targetURL = projectURL.appendingPathComponent(entry.relativePath)
            let checkURL = entry.wasSymlink ? targetURL.deletingLastPathComponent() : targetURL
            guard PathUtilities.isWithinDirectory(checkURL, root: projectURL) else {
                throw HarnessImprovementError.symlinkEscapeBlocked(path: entry.relativePath)
            }

            if !entry.existed {
                if PathUtilities.entryExists(at: targetURL) {
                    try fm.removeItem(at: targetURL)
                }
                restored += 1
                continue
            }

            if entry.wasSymlink, let symTarget = entry.symlinkTarget {
                if PathUtilities.entryExists(at: targetURL) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: targetURL.path, withDestinationPath: symTarget)
                restored += 1
                continue
            }

            guard let blobName = entry.backupBlobName else {
                throw HarnessImprovementError.rollbackFailed("Missing backup blob reference for '\(entry.relativePath)'.")
            }
            let blobURL = blobsDir.appendingPathComponent(blobName)
            guard PathUtilities.isWithinDirectory(blobURL, root: blobsDir) else {
                throw HarnessImprovementError.rollbackFailed("Backup blob path escapes batch directory for '\(entry.relativePath)'.")
            }
            let data = try PathUtilities.safeReadData(at: blobURL)
            if PathUtilities.inspectSymlink(at: targetURL).isSymlink {
                try fm.removeItem(at: targetURL)
            }
            try PathUtilities.atomicWrite(data: data, to: targetURL, followSymlinks: false)
            restored += 1
        }

        return restored
    }

    // MARK: - Transform Execution

    private func applyTransformToText(
        _ transform: HarnessApplyTransform,
        originalText: String,
        format: ConfigFormat,
        allowJSONC: Bool
    ) throws -> String {
        switch transform {
        case let .writeInstructionMarkdown(content):
            return content.hasSuffix("\n") ? content : content + "\n"

        case let .appendGitIgnoreLines(linesToAdd):
            return appendLinesPreservingExisting(originalText: originalText, newLines: linesToAdd)

        case .convertJSONCToStrictJSON:
            let parsed = try JSONCodec.parse(originalText, allowJSONC: true)
            return try JSONCodec.encodeString(parsed, prettyPrinted: true)

        case let .redactStructuredSecrets(replacements):
            return try applySecretReplacements(
                replacements,
                originalText: originalText,
                format: format,
                allowJSONC: allowJSONC
            )

        case let .updateTOMLSettings(topLevel, tables):
            var current = originalText
            for key in topLevel.keys.sorted() {
                if let val = topLevel[key] {
                    current = try TOMLSectionEditor.setTopLevelValue(in: current, key: key, value: val)
                }
            }
            for tableKey in tables.keys.sorted() {
                if let tableValues = tables[tableKey] {
                    let tablePath = tableKey.split(separator: ".").map(String.init)
                    current = try TOMLSectionEditor.upsertTableSection(in: current, tablePath: tablePath, values: tableValues)
                }
            }
            return current

        case let .updateJSONSettings(updates):
            let existing: ConfigValue
            if originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                existing = .object([:])
            } else {
                existing = try JSONCodec.parse(originalText, allowJSONC: allowJSONC)
            }
            var updated = existing
            for keyPath in updates.keys.sorted() {
                if let val = updates[keyPath] {
                    updated = updated.setting(val, atKeyPath: keyPath)
                }
            }
            let merged = SecretRedactor.mergePreservingLocalSecrets(incoming: updated, existingLocal: existing)
            return try JSONCodec.encodeString(merged, prettyPrinted: true)

        case .removeBrokenSymlink:
            return ""

        case let .chained(steps):
            var current = originalText
            var currentAllowJSONC = allowJSONC
            for step in steps {
                if case .convertJSONCToStrictJSON = step {
                    current = try applyTransformToText(step, originalText: current, format: format, allowJSONC: true)
                    currentAllowJSONC = false
                } else {
                    current = try applyTransformToText(step, originalText: current, format: format, allowJSONC: currentAllowJSONC)
                }
            }
            return current
        }
    }

    private func applySecretReplacements(
        _ replacements: [String: String],
        originalText: String,
        format: ConfigFormat,
        allowJSONC: Bool
    ) throws -> String {
        switch format {
        case .json:
            var parsed = try JSONCodec.parse(originalText, allowJSONC: allowJSONC)
            for keyPath in replacements.keys.sorted() {
                if let placeholder = replacements[keyPath] {
                    parsed = replaceAtKeyPathPreservingArrays(in: parsed, keyPath: keyPath, placeholder: placeholder)
                }
            }
            return try JSONCodec.encodeString(parsed, prettyPrinted: true)

        case .toml:
            var current = originalText
            for keyPath in replacements.keys.sorted() {
                guard let placeholder = replacements[keyPath] else { continue }
                current = try replaceTOMLSecret(
                    in: current,
                    keyPath: keyPath,
                    placeholder: placeholder
                )
            }
            return current

        default:
            return originalText
        }
    }

    private func value(in root: ConfigValue, atTokenPath keyPath: String) -> ConfigValue? {
        if !keyPath.contains("[") {
            return root.value(atKeyPath: keyPath)
        }
        var current: ConfigValue = root
        for token in parseKeyPathTokens(keyPath) {
            switch (token, current) {
            case let (.key(k), .object(dict)):
                guard let next = dict[k] else { return nil }
                current = next
            case let (.index(i), .array(arr)) where i >= 0 && i < arr.count:
                current = arr[i]
            default:
                return nil
            }
        }
        return current
    }

    private func replaceAtKeyPathPreservingArrays(
        in value: ConfigValue,
        keyPath: String,
        placeholder: String
    ) -> ConfigValue {
        // Handle keyPaths with `[idx]` if present, otherwise standard `.` path
        if !keyPath.contains("[") {
            return value.setting(.string(placeholder), atKeyPath: keyPath)
        }
        // Fallback: parse bracket segments
        let tokens = parseKeyPathTokens(keyPath)
        return setTokenPath(in: value, tokens: tokens, newValue: .string(placeholder))
    }

    private func replaceTOMLSecret(
        in text: String,
        keyPath: String,
        placeholder: String
    ) throws -> String {
        let rawDoc = try TOMLCodec.parse(text)
        let updatedDoc = replaceAtKeyPathPreservingArrays(in: rawDoc, keyPath: keyPath, placeholder: placeholder)
        let tokens = parseKeyPathTokens(keyPath)
        let keySegments: [String] = tokens.prefix(while: {
            if case .key = $0 { return true }
            return false
        }).compactMap {
            if case let .key(k) = $0 { return k }
            return nil
        }
        guard !keySegments.isEmpty else { return text }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        // First pass: find longest explicit [table] header that is a strict prefix of keySegments
        // (or equal if keyPath has an array index like table.arr[0]).
        let allowEqualLength = tokens.count > keySegments.count
        var bestHeaderPath: [String] = []
        var scanIdx = 0
        while scanIdx < lines.count {
            let trimmed = lines[scanIdx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && !trimmed.hasPrefix("[[") && !trimmed.hasPrefix("#") {
                if let header = parseTOMLTableHeader(trimmed) {
                    let isPrefix = allowEqualLength
                        ? (header.count <= keySegments.count && Array(keySegments.prefix(header.count)) == header)
                        : (header.count < keySegments.count && Array(keySegments.prefix(header.count)) == header)
                    if isPrefix && header.count > bestHeaderPath.count {
                        bestHeaderPath = header
                    }
                }
            }
            scanIdx += 1
        }

        // Second pass: locate matching assignment inside bestHeaderPath
        let rem = Array(keySegments.dropFirst(bestHeaderPath.count))
        if !rem.isEmpty {
            var activeHeader: [String] = []
            var activeIsArrayTable = false
            var i = 0
            while i < lines.count {
                let rawLine = lines[i]
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    i += 1
                    continue
                }
                if trimmed.hasPrefix("[[") {
                    if let h = parseTOMLArrayTableHeader(trimmed) {
                        activeHeader = h
                        activeIsArrayTable = true
                    }
                    i += 1
                    continue
                }
                if trimmed.hasPrefix("[") {
                    if let h = parseTOMLTableHeader(trimmed) {
                        activeHeader = h
                        activeIsArrayTable = false
                    }
                    i += 1
                    continue
                }

                if !activeIsArrayTable && activeHeader == bestHeaderPath,
                   let eqPos = findTOMLEqualsIndex(in: rawLine) {
                    let lhsRaw = String(rawLine[..<eqPos]).trimmingCharacters(in: .whitespaces)
                    if let lhsKeys = parseTOMLKeyPath(lhsRaw),
                       !lhsKeys.isEmpty,
                       lhsKeys.count <= rem.count,
                       Array(rem.prefix(lhsKeys.count)) == lhsKeys,
                       let updatedVal = updatedDoc.value(atPathSegments: bestHeaderPath + lhsKeys) {
                        let endIdx = findTOMLAssignmentEndLine(lines: lines, startLine: i)
                        let indent = String(rawLine.prefix(while: { $0 == " " || $0 == "\t" }))
                        let formattedLHS = lhsKeys.map(TOMLCodec.formatKey).joined(separator: ".")
                        let replacementLine = "\(indent)\(formattedLHS) = \(TOMLCodec.formatInlineValue(updatedVal))"
                        lines.replaceSubrange(i...endIdx, with: [replacementLine])
                        let candidate = lines.joined(separator: "\n") + "\n"
                        _ = try TOMLCodec.parse(candidate)
                        return candidate
                    }
                }

                // Skip multiline value lines cleanly so `[` inside multiline strings isn't mistaken for header
                let endIdx = findTOMLEqualsIndex(in: rawLine) != nil
                    ? findTOMLAssignmentEndLine(lines: lines, startLine: i)
                    : i
                i = endIdx + 1
            }
        }

        // Fallback to TOMLSectionEditor when no existing assignment line matched
        if bestHeaderPath.isEmpty && keySegments.count == 1 {
            return try TOMLSectionEditor.setTopLevelValue(in: text, key: keySegments[0], value: .string(placeholder))
        }
        let tablePath = bestHeaderPath.isEmpty ? Array(keySegments.dropLast()) : bestHeaderPath
        let tableDict = updatedDoc.value(atPathSegments: tablePath)?.objectValue ?? [:]
        return try TOMLSectionEditor.upsertTableSection(in: text, tablePath: tablePath, values: tableDict)
    }

    private func parseTOMLTableHeader(_ trimmedLine: String) -> [String]? {
        guard trimmedLine.hasPrefix("[") && !trimmedLine.hasPrefix("[[") else { return nil }
        let innerStart = trimmedLine.index(after: trimmedLine.startIndex)
        guard let closeIdx = findClosingTOMLBracket(in: trimmedLine, from: innerStart) else { return nil }
        let inner = String(trimmedLine[innerStart..<closeIdx])
        return parseTOMLKeyPath(inner)
    }

    private func parseTOMLArrayTableHeader(_ trimmedLine: String) -> [String]? {
        guard trimmedLine.hasPrefix("[[") else { return nil }
        let innerStart = trimmedLine.index(trimmedLine.startIndex, offsetBy: 2)
        guard let closeIdx = findClosingTOMLBracket(in: trimmedLine, from: innerStart) else { return nil }
        let inner = String(trimmedLine[innerStart..<closeIdx])
        return parseTOMLKeyPath(inner)
    }

    private func findClosingTOMLBracket(in text: String, from start: String.Index) -> String.Index? {
        var inBasic = false
        var inLiteral = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inBasic {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inBasic = false }
            } else if inLiteral {
                if ch == "'" { inLiteral = false }
            } else {
                if ch == "\"" { inBasic = true }
                else if ch == "'" { inLiteral = true }
                else if ch == "]" { return idx }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private func findTOMLEqualsIndex(in line: String) -> String.Index? {
        var inBasic = false
        var inLiteral = false
        var escaped = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if inBasic {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inBasic = false }
            } else if inLiteral {
                if ch == "'" { inLiteral = false }
            } else {
                if ch == "#" { return nil }
                if ch == "\"" { inBasic = true }
                else if ch == "'" { inLiteral = true }
                else if ch == "=" { return idx }
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private func parseTOMLKeyPath(_ raw: String) -> [String]? {
        let chars = Array(raw)
        var i = 0
        var segments: [String] = []

        func skipSpaces() {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }

        while i < chars.count {
            skipSpaces()
            guard i < chars.count else { break }
            let ch = chars[i]
            if ch == "\"" {
                i += 1
                var key = ""
                var escaped = false
                while i < chars.count {
                    let c = chars[i]
                    i += 1
                    if escaped {
                        key.append(c)
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        break
                    } else {
                        key.append(c)
                    }
                }
                segments.append(key)
            } else if ch == "'" {
                i += 1
                var key = ""
                while i < chars.count {
                    let c = chars[i]
                    i += 1
                    if c == "'" { break }
                    key.append(c)
                }
                segments.append(key)
            } else {
                var key = ""
                while i < chars.count && chars[i] != "." && chars[i] != " " && chars[i] != "\t" {
                    key.append(chars[i])
                    i += 1
                }
                guard !key.isEmpty else { return nil }
                segments.append(key)
            }
            skipSpaces()
            if i < chars.count {
                if chars[i] == "." {
                    i += 1
                } else {
                    return nil
                }
            }
        }
        return segments.isEmpty ? nil : segments
    }

    private func findTOMLAssignmentEndLine(lines: [String], startLine: Int) -> Int {
        guard startLine < lines.count, let eqPos = findTOMLEqualsIndex(in: lines[startLine]) else {
            return startLine
        }
        var bracketDepth = 0
        var inMultilineBasic = false
        var inMultilineLiteral = false

        for lineIdx in startLine..<lines.count {
            let line = lines[lineIdx]
            let startIdx = lineIdx == startLine ? line.index(after: eqPos) : line.startIndex
            let chars = Array(line[startIdx...])
            var i = 0
            var inBasic = false
            var inLiteral = false
            var escaped = false

            while i < chars.count {
                let ch = chars[i]
                if inMultilineBasic {
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == "\"" && i + 2 < chars.count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                        inMultilineBasic = false
                        i += 3
                        continue
                    }
                    i += 1
                    continue
                }
                if inMultilineLiteral {
                    if ch == "'" && i + 2 < chars.count && chars[i + 1] == "'" && chars[i + 2] == "'" {
                        inMultilineLiteral = false
                        i += 3
                        continue
                    }
                    i += 1
                    continue
                }
                if inBasic {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inBasic = false }
                    i += 1
                    continue
                }
                if inLiteral {
                    if ch == "'" { inLiteral = false }
                    i += 1
                    continue
                }

                if ch == "#" { break }
                if ch == "\"" {
                    if i + 2 < chars.count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                        inMultilineBasic = true
                        i += 3
                        continue
                    }
                    inBasic = true
                } else if ch == "'" {
                    if i + 2 < chars.count && chars[i + 1] == "'" && chars[i + 2] == "'" {
                        inMultilineLiteral = true
                        i += 3
                        continue
                    }
                    inLiteral = true
                } else if ch == "[" || ch == "{" {
                    bracketDepth += 1
                } else if ch == "]" || ch == "}" {
                    bracketDepth = max(0, bracketDepth - 1)
                }
                i += 1
            }

            if !inMultilineBasic && !inMultilineLiteral && bracketDepth == 0 {
                return lineIdx
            }
        }
        return startLine
    }

    private enum KeyToken {
        case key(String)
        case index(Int)
    }

    private func parseKeyPathTokens(_ path: String) -> [KeyToken] {
        var tokens: [KeyToken] = []
        for segment in path.split(separator: ".").map(String.init) {
            if let openBracket = segment.firstIndex(of: "["),
               let closeBracket = segment.firstIndex(of: "]"),
               openBracket < closeBracket {
                let keyPart = String(segment[..<openBracket])
                if !keyPart.isEmpty { tokens.append(.key(keyPart)) }
                let idxStr = String(segment[segment.index(after: openBracket)..<closeBracket])
                if let idx = Int(idxStr) { tokens.append(.index(idx)) }
            } else {
                tokens.append(.key(segment))
            }
        }
        return tokens
    }

    private func setTokenPath(in value: ConfigValue, tokens: [KeyToken], newValue: ConfigValue) -> ConfigValue {
        guard let head = tokens.first else { return newValue }
        let tail = Array(tokens.dropFirst())
        switch (head, value) {
        case let (.key(k), .object(dict)):
            var copy = dict
            if tail.isEmpty {
                copy[k] = newValue
            } else if let existing = copy[k] {
                copy[k] = setTokenPath(in: existing, tokens: tail, newValue: newValue)
            }
            return .object(copy)
        case let (.index(i), .array(arr)) where i >= 0 && i < arr.count:
            var copy = arr
            if tail.isEmpty {
                copy[i] = newValue
            } else {
                copy[i] = setTokenPath(in: copy[i], tokens: tail, newValue: newValue)
            }
            return .array(copy)
        default:
            return value
        }
    }

    // MARK: - Markdown & Preview Helpers

    private struct InstructionTarget {
        let relativePath: String
        let includeSharedReference: Bool
    }

    private func resolveInstructionTargets(
        project: DiscoveredProject,
        projectURL: URL,
        goalProfile: ProjectGoalProfile,
        userScan: ScanResult
    ) -> [InstructionTarget] {
        var targets: [InstructionTarget] = []
        var seen: Set<String> = []
        let targetTools = Set(goalProfile.targetTools)

        let agentsExists = PathUtilities.entryExists(at: projectURL.appendingPathComponent("AGENTS.md"))
        let claudeExists = PathUtilities.entryExists(at: projectURL.appendingPathComponent("CLAUDE.md"))
        let geminiExists = PathUtilities.entryExists(at: projectURL.appendingPathComponent("GEMINI.md"))
        let cursorRulesExists = PathUtilities.entryExists(at: projectURL.appendingPathComponent(".cursorrules"))

        let wantsShared = goalProfile.preferSharedInstructions
            || targetTools.contains("codex")
            || (targetTools.count >= 2)
            || agentsExists

        if wantsShared {
            if seen.insert("AGENTS.md").inserted {
                targets.append(InstructionTarget(relativePath: "AGENTS.md", includeSharedReference: false))
            }
        }

        if targetTools.contains("claude-code") || claudeExists {
            if seen.insert("CLAUDE.md").inserted {
                targets.append(InstructionTarget(relativePath: "CLAUDE.md", includeSharedReference: wantsShared))
            }
        }

        if (targetTools.contains("gemini-cli") && !wantsShared) || geminiExists {
            if seen.insert("GEMINI.md").inserted {
                targets.append(InstructionTarget(relativePath: "GEMINI.md", includeSharedReference: false))
            }
        }

        if (targetTools.contains("cursor") && !wantsShared) || cursorRulesExists {
            if seen.insert(".cursorrules").inserted {
                targets.append(InstructionTarget(relativePath: ".cursorrules", includeSharedReference: false))
            }
        }

        if targets.isEmpty {
            let fallback = userScan.installedTools.contains(where: { $0.id == "claude-code" }) && !userScan.installedTools.contains(where: { $0.id == "codex" })
                ? "CLAUDE.md"
                : "AGENTS.md"
            targets.append(InstructionTarget(relativePath: fallback, includeSharedReference: false))
        }

        _ = project
        return targets
    }

    private func buildGoalMarkdownBlock(
        projectName: String,
        goalProfile: ProjectGoalProfile,
        includeSharedReference: Bool
    ) -> String {
        var lines: [String] = [Self.goalStartMarker]
        lines.append("## Project Goal & Harness Alignment")
        lines.append("")

        let cleanSummary = SecretRedactor.redactInlineSecrets(goalProfile.summary.trimmingCharacters(in: .whitespacesAndNewlines))
        if !cleanSummary.isEmpty {
            lines.append("- **Project:** \(projectName) — \(cleanSummary)")
        } else {
            lines.append("- **Project:** \(projectName)")
        }

        if !goalProfile.primaryStacks.isEmpty {
            lines.append("- **Primary Stack:** \(goalProfile.primaryStacks.joined(separator: ", "))")
        }

        if includeSharedReference {
            lines.append("- **Shared Instructions:** Keep cross-tool rules synchronized with `AGENTS.md`.")
        }

        if !goalProfile.verificationCommands.isEmpty {
            lines.append("")
            lines.append("### Verification Commands")
            for cmd in goalProfile.verificationCommands {
                let clean = SecretRedactor.redactInlineSecrets(cmd.trimmingCharacters(in: .whitespacesAndNewlines))
                if !clean.isEmpty {
                    lines.append("- `\(clean)`")
                }
            }
        }

        if !goalProfile.priorityGoals.isEmpty {
            lines.append("")
            lines.append("### Priority Goals")
            for goal in goalProfile.priorityGoals {
                let clean = SecretRedactor.redactInlineSecrets(goal.trimmingCharacters(in: .whitespacesAndNewlines))
                if !clean.isEmpty {
                    lines.append("- \(clean)")
                }
            }
        }

        if !goalProfile.constraints.isEmpty {
            lines.append("")
            lines.append("### Constraints & Safety Rules")
            for constraint in goalProfile.constraints {
                let clean = SecretRedactor.redactInlineSecrets(constraint.trimmingCharacters(in: .whitespacesAndNewlines))
                if !clean.isEmpty {
                    lines.append("- \(clean)")
                }
            }
            if goalProfile.preset == .strictSecurity {
                lines.append("- Enforce strict secret hygiene (`${ENV_VAR}` placeholders only) and require approval before destructive operations.")
            }
        }

        lines.append(Self.goalEndMarker)
        return lines.joined(separator: "\n")
    }

    private func mergeInstructionMarkdown(
        existing: String,
        goalBlock: String,
        projectName: String,
        includeSharedReference: Bool
    ) -> String {
        let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedExisting.isEmpty {
            var header = "# \(projectName)\n\n"
            if includeSharedReference {
                header += "See @AGENTS.md for shared project context.\n\n"
            }
            return header + goalBlock + "\n"
        }

        let normalized = existing.replacingOccurrences(of: "\r\n", with: "\n")
        if let startRange = normalized.range(of: Self.goalStartMarker),
           let endRange = normalized.range(of: Self.goalEndMarker, range: startRange.upperBound..<normalized.endIndex) {
            let prefix = String(normalized[..<startRange.lowerBound])
            let suffix = String(normalized[endRange.upperBound...])
            let combined = prefix + goalBlock + suffix
            return combined.hasSuffix("\n") ? combined : combined + "\n"
        }

        let base = normalized.hasSuffix("\n") ? normalized : normalized + "\n"
        return base + "\n" + goalBlock + "\n"
    }

    private func appendLinesPreservingExisting(originalText: String, newLines: [String]) -> String {
        let normalized = originalText.replacingOccurrences(of: "\r\n", with: "\n")
        let existingSet = Set(
            normalized
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        )
        let missing = newLines.filter { !existingSet.contains($0.trimmingCharacters(in: .whitespaces)) }
        guard !missing.isEmpty else {
            return originalText.isEmpty ? "" : (normalized.hasSuffix("\n") ? normalized : normalized + "\n")
        }

        var result = normalized
        if !result.isEmpty && !result.hasSuffix("\n") {
            result += "\n"
        }
        result += missing.joined(separator: "\n") + "\n"
        return result
    }

    private func scrubForPreview(_ text: String, format: ConfigFormat, allowJSONC: Bool) -> String {
        guard !text.isEmpty else { return text }
        switch format {
        case .json:
            if let parsed = (try? JSONCodec.parse(text, allowJSONC: allowJSONC))
                ?? (try? JSONCodec.parse(text, allowJSONC: true)) {
                let (redacted, _) = SecretRedactor.redact(parsed)
                if let encoded = try? JSONCodec.encodeString(redacted, prettyPrinted: true) {
                    return encoded
                }
            }
            return SecretRedactor.redactInlineSecrets(text)
        case .toml:
            if let parsed = try? TOMLCodec.parse(text) {
                let (redacted, _) = SecretRedactor.redact(parsed)
                return TOMLCodec.encode(redacted)
            }
            return SecretRedactor.redactInlineSecrets(text)
        default:
            return SecretRedactor.redactInlineSecrets(text)
        }
    }

    private func validateSyntax(text: String, format: ConfigFormat, allowJSONC: Bool) -> SyntaxValidationResult {
        switch format {
        case .json:
            return JSONCodec.validate(text, allowJSONC: allowJSONC)
        case .toml:
            return TOMLCodec.validate(text)
        case .yaml:
            return YAMLValidator.validate(text)
        case .plist:
            return PlistCodec.validate(text)
        default:
            return .valid
        }
    }

    private func transformIncludesSecretRemediation(_ transform: HarnessApplyTransform) -> Bool {
        switch transform {
        case .redactStructuredSecrets:
            return true
        case let .chained(steps):
            return steps.contains { transformIncludesSecretRemediation($0) }
        default:
            return false
        }
    }

    private func inferFormat(forRelativePath relPath: String) -> ConfigFormat {
        let lower = relPath.lowercased()
        if lower.hasSuffix(".json") || lower.hasSuffix(".jsonc") { return .json }
        if lower.hasSuffix(".toml") { return .toml }
        if lower.hasSuffix(".yml") || lower.hasSuffix(".yaml") { return .yaml }
        if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || lower.hasSuffix(".mdc") { return .markdown }
        if lower.hasSuffix(".plist") { return .plist }
        return .text
    }

    private func allowsJSONC(forRelativePath relPath: String) -> Bool {
        let jsoncPaths: Set<String> = [
            ".vscode/mcp.json",
            ".vscode/settings.json",
            ".cursor/mcp.json",
            ".cursor/hooks.json",
            ".continue/config.json",
            "opencode.json",
            ".zed/settings.json"
        ]
        return jsoncPaths.contains(relPath)
    }

    private func suggestedEnvVarName(forKeyPath keyPath: String) -> String {
        let cleanSegments = keyPath
            .replacingOccurrences(of: "[", with: ".")
            .replacingOccurrences(of: "]", with: "")
            .split(separator: ".")
            .map(String.init)
        let nonNumericSegments = cleanSegments.filter { Int($0) == nil }
        let leaf = nonNumericSegments.last ?? cleanSegments.last ?? "SECRET_VALUE"
        let upperLeaf = toEnvIdentifier(leaf)

        let genericNames: Set<String> = ["TOKEN", "KEY", "SECRET", "PASSWORD", "API_KEY", "VALUE", "AUTHORIZATION", "ARGS"]
        if genericNames.contains(upperLeaf) && nonNumericSegments.count >= 2 {
            // Find meaningful context segment before `env` / `environment`
            let prefixCandidates = nonNumericSegments.dropLast().filter {
                let l = $0.lowercased()
                return l != "env" && l != "environment" && l != "mcpservers" && l != "mcp_servers" && l != "servers"
            }
            if let ctx = prefixCandidates.last {
                let ctxId = toEnvIdentifier(ctx)
                if !ctxId.isEmpty && !upperLeaf.hasPrefix(ctxId) {
                    return "\(ctxId)_\(upperLeaf)"
                }
            }
        }
        return upperLeaf.isEmpty ? "AIENV_SECRET" : upperLeaf
    }

    private func toEnvIdentifier(_ raw: String) -> String {
        var out = ""
        var prevWasUnderscore = false
        let chars = Array(raw)
        for (i, ch) in chars.enumerated() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                if ch.isUppercase && i > 0 && chars[i - 1].isLowercase && !prevWasUnderscore {
                    out.append("_")
                }
                out.append(ch.uppercased())
                prevWasUnderscore = false
            } else if !out.isEmpty && !prevWasUnderscore {
                out.append("_")
                prevWasUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        if let first = out.first, first.isNumber {
            out = "ENV_" + out
        }
        return out
    }

    private func relativePath(of url: URL, within root: URL) -> String? {
        let stdTarget = url.standardizedFileURL.path
        let stdRoot = root.standardizedFileURL.path
        let prefix = stdRoot.hasSuffix("/") ? stdRoot : stdRoot + "/"
        if stdTarget.hasPrefix(prefix) {
            return String(stdTarget.dropFirst(prefix.count))
        }
        return nil
    }

    private func makeBatchId(projectName: String) -> String {
        let slugChars = projectName.lowercased().map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) ? ch : "-"
        }
        let slug = String(slugChars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let safeSlug = slug.isEmpty ? "project" : String(slug.prefix(32))

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let ts = formatter.string(from: Date())
        let shortUUID = UUID().uuidString.prefix(8).lowercased()
        return "\(safeSlug)-\(ts)-\(shortUUID)"
    }

    private func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }
}
