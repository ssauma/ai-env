import Foundation

/// Analyzes global AI instruction files (CLAUDE.md, AGENTS.md, GEMINI.md, rules/*) and builds redacted assessment context.
public enum InstructionAnalyzer {
    public static func analyze(scan: ScanResult, homeDirectory: URL) -> InstructionInventory {
        var documents: [InstructionDocumentInfo] = []

        for tool in scan.installedTools {
            for item in tool.items where item.exists && item.rule.kind == .rules {
                if item.isDirectory {
                    for child in item.children where !child.isDirectory {
                        let ext = child.resolvedURL.pathExtension.lowercased()
                        guard ext == "md" || ext == "markdown" || ext == "txt" || ext == "mdc" || ext.isEmpty else {
                            continue
                        }
                        let fullContracted = PathUtilities.contractTilde(child.resolvedURL, homeDirectory: homeDirectory)
                        if let doc = readDocument(
                            url: child.resolvedURL,
                            toolId: tool.id,
                            toolName: tool.rule.name,
                            itemId: item.rule.id,
                            displayPath: fullContracted
                        ) {
                            documents.append(doc)
                        }
                    }
                } else {
                    if let doc = readDocument(
                        url: item.resolvedURL,
                        toolId: tool.id,
                        toolName: tool.rule.name,
                        itemId: item.rule.id,
                        displayPath: item.rule.path
                    ) {
                        documents.append(doc)
                    }
                }
            }
        }

        let totalTokens = documents.reduce(0) { $0 + $1.estimatedTokens }

        // Compute heading overlap across distinct tools
        var headingsByTool: [String: Set<String>] = [:]
        var headingDisplayByNorm: [String: String] = [:]
        for doc in documents {
            for heading in doc.headings {
                let norm = normalizeHeading(heading)
                guard !norm.isEmpty else { continue }
                headingsByTool[doc.toolId, default: []].insert(norm)
                if headingDisplayByNorm[norm] == nil {
                    headingDisplayByNorm[norm] = heading
                }
            }
        }

        var headingToolCounts: [String: Int] = [:]
        for (_, set) in headingsByTool {
            for norm in set {
                headingToolCounts[norm, default: 0] += 1
            }
        }

        let sharedOverlap = headingToolCounts
            .filter { $0.value > 1 }
            .keys
            .compactMap { headingDisplayByNorm[$0] }
            .sorted()

        var uniqueByTool: [String: [String]] = [:]
        for (toolId, set) in headingsByTool {
            let unique = set.filter { (headingToolCounts[$0] ?? 0) == 1 }
                .compactMap { headingDisplayByNorm[$0] }
                .sorted()
            if !unique.isEmpty {
                uniqueByTool[toolId] = unique
            }
        }

        return InstructionInventory(
            documents: documents,
            totalEstimatedTokens: totalTokens,
            sharedHeadingOverlap: sharedOverlap,
            uniqueHeadingsByTool: uniqueByTool
        )
    }

    public static func buildAssessmentContextPayload(
        scan: ScanResult,
        inventory: InstructionInventory,
        focus: AssessmentFocus
    ) -> String {
        let settingsMatrix = CrossProviderComparator.buildSettingsMatrix(from: scan)
        let mcpMatrix = CrossProviderComparator.buildMCPMatrix(from: scan)
        let assetMatrix = CrossProviderComparator.buildAssetMatrix(from: scan)

        var root: [String: ConfigValue] = [
            "focus": .string(focus.rawValue),
            "rulesetVersion": .string(scan.rulesetVersion),
            "installedTools": .array(scan.installedTools.map { tool in
                .object([
                    "id": .string(tool.id),
                    "name": .string(tool.rule.name),
                    "provider": .string(tool.rule.provider),
                    "category": .string(tool.rule.category.rawValue),
                    "existingItemCount": .int(Int64(tool.existingItemCount)),
                    "errorCount": .int(Int64(tool.errorCount))
                ])
            }),
            "diagnostics": .array(scan.diagnostics.map { issue in
                .object([
                    "severity": .string(issue.severity.rawValue),
                    "toolId": .string(issue.toolId),
                    "title": .string(issue.title),
                    "detail": .string(issue.detail)
                ])
            })
        ]

        if focus != .instructionsOnly {
            root["settingsComparison"] = .array(settingsMatrix.rows.map { row in
                .object([
                    "setting": .string(row.label),
                    "hasDifference": .bool(row.hasDifference),
                    "valuesByToolId": .object(row.valuesByToolId.mapValues(ConfigValue.string))
                ])
            })

            root["mcpComparison"] = .array(mcpMatrix.rows.map { row in
                var states: [String: ConfigValue] = [:]
                for (toolId, cell) in row.cellsByToolId {
                    switch cell {
                    case let .present(entry):
                        states[toolId] = .string("present (\(entry.command ?? entry.url ?? entry.transport))")
                    case .disabled:
                        states[toolId] = .string("disabled")
                    case .missing:
                        states[toolId] = .string("missing")
                    }
                }
                return .object([
                    "server": .string(row.serverName),
                    "hasConfigConflict": .bool(row.hasConfigConflict),
                    "isPartialCoverage": .bool(row.isPartialCoverage),
                    "tools": .object(states)
                ])
            })

            let brokenOrDriftingAssets = assetMatrix.rows.filter(\.hasDrift).prefix(40)
            root["assetDriftSample"] = .array(brokenOrDriftingAssets.map { row in
                .object([
                    "asset": .string(row.assetName),
                    "kind": .string(row.kind.rawValue),
                    "hasDrift": .bool(row.hasDrift)
                ])
            })
        }

        if focus != .securityAndDrift {
            root["instructionDocuments"] = .array(inventory.documents.map { doc in
                .object([
                    "toolId": .string(doc.toolId),
                    "toolName": .string(doc.toolName),
                    "itemId": .string(doc.itemId),
                    "path": .string(doc.path),
                    "lineCount": .int(Int64(doc.lineCount)),
                    "byteCount": .int(Int64(doc.byteCount)),
                    "estimatedTokens": .int(Int64(doc.estimatedTokens)),
                    "headings": .array(doc.headings.map(ConfigValue.string)),
                    "content": .string(doc.redactedContent)
                ])
            })
            root["instructionOverlap"] = .object([
                "totalEstimatedTokens": .int(Int64(inventory.totalEstimatedTokens)),
                "sharedHeadings": .array(inventory.sharedHeadingOverlap.map(ConfigValue.string))
            ])
        }

        return (try? JSONCodec.encodeString(.object(root), prettyPrinted: true)) ?? "{}"
    }

    // MARK: - Private Helpers

    private static func readDocument(
        url: URL,
        toolId: String,
        toolName: String,
        itemId: String,
        displayPath: String
    ) -> InstructionDocumentInfo? {
        guard let data = try? Data(contentsOf: url),
              let rawText = String(data: data, encoding: .utf8) else {
            return nil
        }

        let redacted = redactSecretsInMarkdown(rawText)
        let lines = rawText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let nonTrailingCount = (lines.last == "" && lines.count > 1) ? lines.count - 1 : lines.count
        let headings = extractHeadings(from: lines)
        let estimatedTokens = estimateTokenCount(for: rawText)

        let maxChars = 24_000
        let boundedContent = redacted.count > maxChars
            ? String(redacted.prefix(maxChars)) + "\n\n... [truncated for assessment prompt]"
            : redacted

        return InstructionDocumentInfo(
            toolId: toolId,
            toolName: toolName,
            itemId: itemId,
            path: displayPath,
            lineCount: nonTrailingCount,
            byteCount: data.count,
            estimatedTokens: estimatedTokens,
            headings: headings,
            redactedContent: boundedContent
        )
    }

    public static func estimateTokenCount(for text: String) -> Int {
        if text.isEmpty { return 0 }
        // Heuristic supporting ASCII (~4 chars/token) & CJK (~2 chars/token)
        var units = 0.0
        for scalar in text.unicodeScalars {
            if scalar.value > 0x2E80 {
                units += 0.55
            } else {
                units += 0.25
            }
        }
        return max(1, Int(units.rounded()))
    }

    private static func extractHeadings(from lines: [String]) -> [String] {
        var headings: [String] = []
        var inCodeBlock = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            guard !inCodeBlock else { continue }
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" || $0 == " " })
                if !title.isEmpty {
                    headings.append(String(title))
                }
            }
        }
        return headings
    }

    private static func normalizeHeading(_ heading: String) -> String {
        heading.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: "", options: .regularExpression)
    }

    private static func redactSecretsInMarkdown(_ text: String) -> String {
        let pattern = #"(sk-[A-Za-z0-9_\-]{12,}|gh[pous]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,}|AIza[0-9A-Za-z\-_]{16,}|xox[bp]-[A-Za-z0-9\-]{12,})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: SecretRedactor.redactedPlaceholder)
    }
}
