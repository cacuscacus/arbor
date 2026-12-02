import Foundation

/// Git status for a file or rolled-up ancestor folder, ordered by visual severity.
nonisolated enum GitFileStatus: Int, Comparable, Hashable, Sendable {
    case ignored = 0
    case untracked = 1
    case added = 2
    case renamed = 3
    case deleted = 4
    case modified = 5
    case conflicted = 6

    static func < (lhs: GitFileStatus, rhs: GitFileStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var shortCode: String {
        switch self {
        case .ignored: return "I"
        case .untracked: return "U"
        case .added: return "A"
        case .renamed: return "R"
        case .deleted: return "D"
        case .modified: return "M"
        case .conflicted: return "!"
        }
    }

    var label: String {
        switch self {
        case .ignored: return "Ignored"
        case .untracked: return "Untracked"
        case .added: return "Added"
        case .renamed: return "Renamed"
        case .deleted: return "Deleted"
        case .modified: return "Modified"
        case .conflicted: return "Conflicted"
        }
    }

    /// Whether this status propagates upward to parent folders as a dirty indicator.
    var rollsUpToFolder: Bool {
        self != .ignored
    }
}

/// Immutable snapshot of a Git repository's branch and file/folder statuses.
nonisolated struct GitRepoSnapshot: Equatable, Sendable {
    let repoRootPath: String
    let branchName: String
    let isDetached: Bool
    let ahead: Int
    let behind: Int
    let fileStatuses: [String: GitFileStatus]
    let folderStatuses: [String: GitFileStatus]
    let modifiedCount: Int
    let untrackedCount: Int
    let stagedCount: Int

    var isDirty: Bool {
        modifiedCount > 0 || untrackedCount > 0 || stagedCount > 0
    }

    /// Resolves the ambient Git status for a canonical local file or folder path.
    func status(forPath path: String, isDirectory: Bool) -> GitFileStatus? {
        let normalized = Self.normalizePath(path)
        if let direct = fileStatuses[normalized] {
            return direct
        }
        if isDirectory, let rolled = folderStatuses[normalized] {
            return rolled
        }
        return nil
    }

    /// `true` when the file exists in `HEAD` and has working-tree or staged changes to diff.
    func canDiffAgainstHead(path: String) -> Bool {
        let normalized = Self.normalizePath(path)
        guard let status = fileStatuses[normalized] else { return false }
        switch status {
        case .modified, .renamed, .conflicted:
            return true
        case .ignored, .untracked, .added, .deleted:
            return false
        }
    }

    /// Repo-relative path for `git show HEAD:<relPath>`.
    func repoRelativePath(forPath path: String) -> String? {
        let normalizedRoot = Self.normalizePath(repoRootPath)
        let normalizedPath = Self.normalizePath(path)
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
        guard normalizedPath.hasPrefix(prefix) else { return nil }
        return String(normalizedPath.dropFirst(prefix.count))
    }

    var summaryTooltip: String {
        var parts: [String] = [isDetached ? "Detached HEAD (\(branchName))" : "Branch \(branchName)"]
        if ahead > 0 { parts.append("↑\(ahead) ahead") }
        if behind > 0 { parts.append("↓\(behind) behind") }
        if modifiedCount > 0 { parts.append("\(modifiedCount) modified") }
        if stagedCount > 0 { parts.append("\(stagedCount) staged") }
        if untrackedCount > 0 { parts.append("\(untrackedCount) untracked") }
        if !isDirty { parts.append("clean") }
        return parts.joined(separator: " · ")
    }

    static func normalizePath(_ path: String) -> String {
        if path.count > 1 && path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }
}

/// Pure parser for `git status --porcelain=v2 --branch -z --ignored=matching`.
nonisolated enum GitStatusParser {
    static func parsePorcelainV2Z(_ data: Data, repoRootPath: String) -> GitRepoSnapshot {
        let normalizedRoot = GitRepoSnapshot.normalizePath(repoRootPath)
        let records = splitNULRecords(data)

        var branchHead: String?
        var branchOID: String?
        var ahead = 0
        var behind = 0
        var fileStatuses: [String: GitFileStatus] = [:]
        var folderStatuses: [String: GitFileStatus] = [:]
        var modifiedCount = 0
        var untrackedCount = 0
        var stagedCount = 0

        var i = 0
        while i < records.count {
            let record = records[i]
            i += 1
            guard !record.isEmpty else { continue }

            if record.hasPrefix("# ") {
                if record.hasPrefix("# branch.head ") {
                    branchHead = String(record.dropFirst("# branch.head ".count))
                } else if record.hasPrefix("# branch.oid ") {
                    branchOID = String(record.dropFirst("# branch.oid ".count))
                } else if record.hasPrefix("# branch.ab ") {
                    let ab = record.dropFirst("# branch.ab ".count).split(separator: " ")
                    if ab.count >= 2 {
                        ahead = Int(ab[0].dropFirst()) ?? 0
                        behind = Int(ab[1].dropFirst()) ?? 0
                    }
                }
                continue
            }

            if record.hasPrefix("1 ") {
                // Ordinary changed entry: 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
                guard let parsed = parseChangedRecord(record, headerFields: 8) else { continue }
                let (xy, relPath) = parsed
                let status = classifyXY(xy)
                recordCounts(xy: xy, modified: &modifiedCount, staged: &stagedCount)
                insertStatus(
                    status,
                    relPath: relPath,
                    repoRoot: normalizedRoot,
                    fileStatuses: &fileStatuses,
                    folderStatuses: &folderStatuses
                )
                continue
            }

            if record.hasPrefix("2 ") {
                // Renamed/copied entry: 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>\0<origPath>
                guard let parsed = parseChangedRecord(record, headerFields: 9) else { continue }
                // Consume the following NUL-terminated origPath record.
                if i < records.count { i += 1 }
                let (xy, relPath) = parsed
                let status = classifyXY(xy, defaultStatus: .renamed)
                recordCounts(xy: xy, modified: &modifiedCount, staged: &stagedCount)
                insertStatus(
                    status,
                    relPath: relPath,
                    repoRoot: normalizedRoot,
                    fileStatuses: &fileStatuses,
                    folderStatuses: &folderStatuses
                )
                continue
            }

            if record.hasPrefix("u ") {
                // Unmerged entry: u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
                guard let parsed = parseChangedRecord(record, headerFields: 10) else { continue }
                modifiedCount += 1
                insertStatus(
                    .conflicted,
                    relPath: parsed.relPath,
                    repoRoot: normalizedRoot,
                    fileStatuses: &fileStatuses,
                    folderStatuses: &folderStatuses
                )
                continue
            }

            if record.hasPrefix("? ") {
                let relPath = String(record.dropFirst(2))
                untrackedCount += 1
                insertStatus(
                    .untracked,
                    relPath: relPath,
                    repoRoot: normalizedRoot,
                    fileStatuses: &fileStatuses,
                    folderStatuses: &folderStatuses
                )
                continue
            }

            if record.hasPrefix("! ") {
                let relPath = String(record.dropFirst(2))
                insertStatus(
                    .ignored,
                    relPath: relPath,
                    repoRoot: normalizedRoot,
                    fileStatuses: &fileStatuses,
                    folderStatuses: &folderStatuses
                )
                continue
            }
        }

        let isDetached = (branchHead == "(detached)")
        let resolvedBranch: String
        if isDetached {
            if let oid = branchOID, oid != "(initial)", oid.count >= 7 {
                resolvedBranch = "@\(oid.prefix(7))"
            } else {
                resolvedBranch = "HEAD"
            }
        } else if let branchHead, !branchHead.isEmpty {
            resolvedBranch = branchHead
        } else {
            resolvedBranch = "HEAD"
        }

        return GitRepoSnapshot(
            repoRootPath: normalizedRoot,
            branchName: resolvedBranch,
            isDetached: isDetached,
            ahead: ahead,
            behind: behind,
            fileStatuses: fileStatuses,
            folderStatuses: folderStatuses,
            modifiedCount: modifiedCount,
            untrackedCount: untrackedCount,
            stagedCount: stagedCount
        )
    }

    private static func splitNULRecords(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        var result: [String] = []
        var start = data.startIndex
        while let idx = data[start...].firstIndex(of: 0) {
            if idx > start {
                result.append(String(decoding: data[start..<idx], as: UTF8.self))
            }
            start = data.index(after: idx)
        }
        if start < data.endIndex {
            result.append(String(decoding: data[start..<data.endIndex], as: UTF8.self))
        }
        return result
    }

    /// Extracts `<XY>` (field 1) and the space-safe trailing `<path>` after `headerFields` space separators.
    private static func parseChangedRecord(
        _ record: String,
        headerFields: Int
    ) -> (xy: String, relPath: String)? {
        var spacesSeen = 0
        var cursor = record.startIndex
        var field1Start: String.Index?
        var field1End: String.Index?

        while cursor < record.endIndex {
            if record[cursor] == " " {
                spacesSeen += 1
                let next = record.index(after: cursor)
                if spacesSeen == 1 {
                    field1Start = next
                } else if spacesSeen == 2 {
                    field1End = cursor
                }
                if spacesSeen == headerFields {
                    guard let s = field1Start, let e = field1End, s < e else { return nil }
                    let xy = String(record[s..<e])
                    let path = String(record[next...])
                    return (xy, path)
                }
            }
            cursor = record.index(after: cursor)
        }
        return nil
    }

    private static func classifyXY(_ xy: String, defaultStatus: GitFileStatus = .modified) -> GitFileStatus {
        let chars = Array(xy)
        let x = chars.first ?? "."
        let y = chars.count > 1 ? chars[1] : "."

        if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
            return .conflicted
        }
        if y == "M" || x == "M" || x == "T" || y == "T" {
            return .modified
        }
        if y == "D" || x == "D" {
            return .deleted
        }
        if x == "R" || y == "R" || x == "C" || y == "C" {
            return .renamed
        }
        if x == "A" || y == "A" {
            return .added
        }
        return defaultStatus
    }

    private static func recordCounts(xy: String, modified: inout Int, staged: inout Int) {
        let chars = Array(xy)
        let x = chars.first ?? "."
        let y = chars.count > 1 ? chars[1] : "."
        if x != "." { staged += 1 }
        if y != "." { modified += 1 }
    }

    private static func insertStatus(
        _ status: GitFileStatus,
        relPath rawRel: String,
        repoRoot: String,
        fileStatuses: inout [String: GitFileStatus],
        folderStatuses: inout [String: GitFileStatus]
    ) {
        let rel = rawRel.hasSuffix("/") ? String(rawRel.dropLast()) : rawRel
        guard !rel.isEmpty else { return }

        let fullPath = repoRoot == "/" ? "/\(rel)" : "\(repoRoot)/\(rel)"
        if let existing = fileStatuses[fullPath] {
            if status > existing {
                fileStatuses[fullPath] = status
            }
        } else {
            fileStatuses[fullPath] = status
        }

        guard status.rollsUpToFolder else { return }
        var parent = (fullPath as NSString).deletingLastPathComponent
        while parent.count >= repoRoot.count, parent.hasPrefix(repoRoot) {
            if let existing = folderStatuses[parent] {
                if status > existing {
                    folderStatuses[parent] = status
                }
            } else {
                folderStatuses[parent] = status
            }
            if parent == repoRoot || parent == "/" { break }
            let next = (parent as NSString).deletingLastPathComponent
            if next == parent { break }
            parent = next
        }
    }
}

// MARK: - Word-Level Inline Diff Engine (Quick Diff)

/// A contiguous run of text inside a changed diff line.
nonisolated struct InlineDiffSegment: Equatable, Sendable {
    let text: String
    let isHighlighted: Bool
}

/// Computes word- and token-level inline highlights between an old and new line.
nonisolated enum WordDiffEngine {
    /// Guard against pathological minified lines so diff rendering stays instant.
    static let maxTokensPerLine = 500

    static func diff(
        oldLine: String,
        newLine: String
    ) -> (old: [InlineDiffSegment], new: [InlineDiffSegment]) {
        guard oldLine != newLine else {
            let seg = oldLine.isEmpty ? [] : [InlineDiffSegment(text: oldLine, isHighlighted: false)]
            return (seg, seg)
        }
        guard !oldLine.isEmpty else {
            return ([], [InlineDiffSegment(text: newLine, isHighlighted: true)])
        }
        guard !newLine.isEmpty else {
            return ([InlineDiffSegment(text: oldLine, isHighlighted: true)], [])
        }

        let oldTokens = tokenize(oldLine)
        let newTokens = tokenize(newLine)
        if oldTokens.count > maxTokensPerLine || newTokens.count > maxTokensPerLine {
            return (
                [InlineDiffSegment(text: oldLine, isHighlighted: false)],
                [InlineDiffSegment(text: newLine, isHighlighted: false)]
            )
        }

        let difference = newTokens.difference(from: oldTokens)
        var removedIndices = Set<Int>()
        var insertedIndices = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                removedIndices.insert(offset)
            case .insert(let offset, _, _):
                insertedIndices.insert(offset)
            }
        }

        return (
            merge(tokens: oldTokens, highlighted: removedIndices),
            merge(tokens: newTokens, highlighted: insertedIndices)
        )
    }

    private static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var idx = line.startIndex

        while idx < line.endIndex {
            let start = idx
            let ch = line[idx]
            if ch.isLetter || ch.isNumber || ch == "_" {
                while idx < line.endIndex, (line[idx].isLetter || line[idx].isNumber || line[idx] == "_") {
                    idx = line.index(after: idx)
                }
            } else if ch.isWhitespace {
                while idx < line.endIndex, line[idx].isWhitespace {
                    idx = line.index(after: idx)
                }
            } else {
                idx = line.index(after: idx)
            }
            tokens.append(String(line[start..<idx]))
        }
        return tokens
    }

    private static func merge(tokens: [String], highlighted: Set<Int>) -> [InlineDiffSegment] {
        var result: [InlineDiffSegment] = []
        for (idx, token) in tokens.enumerated() {
            let isHit = highlighted.contains(idx)
            if let last = result.last, last.isHighlighted == isHit {
                result[result.count - 1] = InlineDiffSegment(text: last.text + token, isHighlighted: isHit)
            } else {
                result.append(InlineDiffSegment(text: token, isHighlighted: isHit))
            }
        }
        return result
    }
}
