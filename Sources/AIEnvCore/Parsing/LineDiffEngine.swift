import Foundation

public enum DiffLineKind: String, Sendable, Equatable {
    case context
    case added
    case removed
}

public struct DiffLine: Identifiable, Sendable, Equatable {
    public let id: Int
    public let kind: DiffLineKind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(id: Int, kind: DiffLineKind, oldLineNumber: Int?, newLineNumber: Int?, text: String) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }

    public var prefixSymbol: String {
        switch kind {
        case .context: return " "
        case .added: return "+"
        case .removed: return "-"
        }
    }
}

public struct DiffResult: Sendable, Equatable {
    public let lines: [DiffLine]
    public let addedCount: Int
    public let removedCount: Int

    public init(lines: [DiffLine], addedCount: Int, removedCount: Int) {
        self.lines = lines
        self.addedCount = addedCount
        self.removedCount = removedCount
    }

    public var hasChanges: Bool {
        addedCount > 0 || removedCount > 0
    }

    public var unifiedText: String {
        lines.map { "\($0.prefixSymbol) \($0.text)" }.joined(separator: "\n")
    }
}

/// Pure Swift Myers/LCS line-diff engine for config previews and snapshot comparisons.
public enum LineDiffEngine {
    public static func diff(original: String, modified: String, maxExactMatrixCells: Int = 2_000_000) -> DiffResult {
        if original == modified {
            let lines = splitLines(original).enumerated().map { idx, line in
                DiffLine(id: idx, kind: .context, oldLineNumber: idx + 1, newLineNumber: idx + 1, text: line)
            }
            return DiffResult(lines: lines, addedCount: 0, removedCount: 0)
        }

        let oldLines = splitLines(original)
        let newLines = splitLines(modified)

        // Trim shared prefix and suffix to keep DP matrix small even on large files
        var prefixCount = 0
        while prefixCount < oldLines.count && prefixCount < newLines.count && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < (oldLines.count - prefixCount)
            && suffixCount < (newLines.count - prefixCount)
            && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let midOld = Array(oldLines[prefixCount..<(oldLines.count - suffixCount)])
        let midNew = Array(newLines[prefixCount..<(newLines.count - suffixCount)])

        var resultLines: [DiffLine] = []
        var nextId = 0

        for i in 0..<prefixCount {
            resultLines.append(DiffLine(
                id: nextId,
                kind: .context,
                oldLineNumber: i + 1,
                newLineNumber: i + 1,
                text: oldLines[i]
            ))
            nextId += 1
        }

        var added = 0
        var removed = 0

        if midOld.count * midNew.count <= maxExactMatrixCells {
            let midDiff = lcsDiff(
                midOld: midOld,
                midNew: midNew,
                oldOffset: prefixCount,
                newOffset: prefixCount,
                startId: &nextId
            )
            for line in midDiff {
                if line.kind == .added { added += 1 }
                if line.kind == .removed { removed += 1 }
            }
            resultLines.append(contentsOf: midDiff)
        } else {
            // Fallback for massive diffs to avoid excessive memory allocation
            for (idx, line) in midOld.enumerated() {
                resultLines.append(DiffLine(
                    id: nextId,
                    kind: .removed,
                    oldLineNumber: prefixCount + idx + 1,
                    newLineNumber: nil,
                    text: line
                ))
                nextId += 1
                removed += 1
            }
            for (idx, line) in midNew.enumerated() {
                resultLines.append(DiffLine(
                    id: nextId,
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: prefixCount + idx + 1,
                    text: line
                ))
                nextId += 1
                added += 1
            }
        }

        let oldSuffixStart = oldLines.count - suffixCount
        let newSuffixStart = newLines.count - suffixCount
        for i in 0..<suffixCount {
            resultLines.append(DiffLine(
                id: nextId,
                kind: .context,
                oldLineNumber: oldSuffixStart + i + 1,
                newLineNumber: newSuffixStart + i + 1,
                text: oldLines[oldSuffixStart + i]
            ))
            nextId += 1
        }

        return DiffResult(lines: resultLines, addedCount: added, removedCount: removed)
    }

    private static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var parts = normalized.components(separatedBy: "\n")
        if parts.last == "" {
            parts.removeLast()
        }
        return parts
    }

    private static func lcsDiff(
        midOld: [String],
        midNew: [String],
        oldOffset: Int,
        newOffset: Int,
        startId: inout Int
    ) -> [DiffLine] {
        let m = midOld.count
        let n = midNew.count
        if m == 0 && n == 0 { return [] }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if midOld[i] == midNew[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var lines: [DiffLine] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if midOld[i] == midNew[j] {
                lines.append(DiffLine(
                    id: startId,
                    kind: .context,
                    oldLineNumber: oldOffset + i + 1,
                    newLineNumber: newOffset + j + 1,
                    text: midOld[i]
                ))
                startId += 1
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                lines.append(DiffLine(
                    id: startId,
                    kind: .removed,
                    oldLineNumber: oldOffset + i + 1,
                    newLineNumber: nil,
                    text: midOld[i]
                ))
                startId += 1
                i += 1
            } else {
                lines.append(DiffLine(
                    id: startId,
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: newOffset + j + 1,
                    text: midNew[j]
                ))
                startId += 1
                j += 1
            }
        }

        while i < m {
            lines.append(DiffLine(
                id: startId,
                kind: .removed,
                oldLineNumber: oldOffset + i + 1,
                newLineNumber: nil,
                text: midOld[i]
            ))
            startId += 1
            i += 1
        }

        while j < n {
            lines.append(DiffLine(
                id: startId,
                kind: .added,
                oldLineNumber: nil,
                newLineNumber: newOffset + j + 1,
                text: midNew[j]
            ))
            startId += 1
            j += 1
        }

        return lines
    }
}
