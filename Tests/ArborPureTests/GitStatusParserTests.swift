import Foundation
import Testing
@testable import ArborPure

@Suite("GitStatusParser & WordDiffEngine")
struct GitStatusParserTests {
    @Test("Parses branch header, ahead/behind, ordinary entries, renames, untracked, ignored, and conflicts")
    func parsesPorcelainV2Z() {
        let records: [String] = [
            "# branch.oid 0123456789abcdef0123456789abcdef01234567",
            "# branch.head feat/ambient-git",
            "# branch.upstream origin/feat/ambient-git",
            "# branch.ab +3 -1",
            "1 .M N... 100644 100644 100644 aaa bbb src/App/Main.swift",
            "1 A. N... 000000 100644 100644 000 ccc src/NewFile.swift",
            "1 .D N... 100644 100644 000000 ddd eee docs/Old.md",
            "2 R. N... 100644 100644 100644 fff 111 R100 src/Renamed File.swift",
            "src/Original File.swift",
            "u UU N... 100644 100644 100644 100644 222 333 444 conflict/Merge.swift",
            "? scratch/notes.txt",
            "! build/output.o",
            "! .build/",
        ]
        let payload = Data((records.joined(separator: "\0") + "\0").utf8)

        let snapshot = GitStatusParser.parsePorcelainV2Z(
            payload,
            repoRootPath: "/Users/dev/repo"
        )

        #expect(snapshot.branchName == "feat/ambient-git")
        #expect(!snapshot.isDetached)
        #expect(snapshot.ahead == 3)
        #expect(snapshot.behind == 1)
        #expect(snapshot.isDirty)
        #expect(snapshot.untrackedCount == 1)
        #expect(snapshot.stagedCount == 2) // A. and R.
        #expect(snapshot.modifiedCount == 3) // Main.swift (.M), Old.md (.D), Merge.swift (UU)

        #expect(snapshot.status(forPath: "/Users/dev/repo/src/App/Main.swift", isDirectory: false) == .modified)
        #expect(snapshot.status(forPath: "/Users/dev/repo/src/NewFile.swift", isDirectory: false) == .added)
        #expect(snapshot.status(forPath: "/Users/dev/repo/docs/Old.md", isDirectory: false) == .deleted)
        #expect(snapshot.status(forPath: "/Users/dev/repo/src/Renamed File.swift", isDirectory: false) == .renamed)
        #expect(snapshot.status(forPath: "/Users/dev/repo/src/Original File.swift", isDirectory: false) == nil)
        #expect(snapshot.status(forPath: "/Users/dev/repo/conflict/Merge.swift", isDirectory: false) == .conflicted)
        #expect(snapshot.status(forPath: "/Users/dev/repo/scratch/notes.txt", isDirectory: false) == .untracked)
        #expect(snapshot.status(forPath: "/Users/dev/repo/build/output.o", isDirectory: false) == .ignored)
        #expect(snapshot.status(forPath: "/Users/dev/repo/.build", isDirectory: true) == .ignored)
    }

    @Test("Rolls up highest-priority status to ancestor folders while skipping ignored files")
    func folderRollupPriority() {
        let records: [String] = [
            "# branch.head main",
            "? nested/a/untracked.txt",
            "1 A. N... 000000 100644 100644 000 111 nested/b/added.swift",
            "1 .M N... 100644 100644 100644 111 222 nested/c/mod.swift",
            "u UU N... 100644 100644 100644 100644 111 222 333 nested/d/conflict.swift",
            "! ignored_only/temp.log",
        ]
        let payload = Data((records.joined(separator: "\0") + "\0").utf8)
        let snapshot = GitStatusParser.parsePorcelainV2Z(payload, repoRootPath: "/repo")

        #expect(snapshot.status(forPath: "/repo/nested/a", isDirectory: true) == .untracked)
        #expect(snapshot.status(forPath: "/repo/nested/b", isDirectory: true) == .added)
        #expect(snapshot.status(forPath: "/repo/nested/c", isDirectory: true) == .modified)
        #expect(snapshot.status(forPath: "/repo/nested/d", isDirectory: true) == .conflicted)
        // Parent `nested` picks the highest priority across a/b/c/d -> .conflicted
        #expect(snapshot.status(forPath: "/repo/nested", isDirectory: true) == .conflicted)
        // Ignored files must NOT mark their parent folder dirty
        #expect(snapshot.status(forPath: "/repo/ignored_only", isDirectory: true) == nil)
    }

    @Test("Handles detached HEAD with short SHA fallback")
    func detachedHead() {
        let payload = Data(([
            "# branch.oid deadbeefcafebabe1234567890",
            "# branch.head (detached)",
        ].joined(separator: "\0") + "\0").utf8)

        let snapshot = GitStatusParser.parsePorcelainV2Z(payload, repoRootPath: "/repo")
        #expect(snapshot.isDetached)
        #expect(snapshot.branchName == "@deadbee")
        #expect(!snapshot.isDirty)
    }

    @Test("Determines which files can be diffed against HEAD and resolves repo-relative paths")
    func diffAgainstHeadEligibility() {
        let payload = Data(([
            "# branch.head main",
            "1 .M N... 100644 100644 100644 111 222 a.swift",
            "1 A. N... 000000 100644 100644 000 222 added.swift",
            "? new.swift",
            "! ignored.o",
        ].joined(separator: "\0") + "\0").utf8)

        let snapshot = GitStatusParser.parsePorcelainV2Z(payload, repoRootPath: "/repo/")

        #expect(snapshot.canDiffAgainstHead(path: "/repo/a.swift"))
        #expect(!snapshot.canDiffAgainstHead(path: "/repo/added.swift"))
        #expect(!snapshot.canDiffAgainstHead(path: "/repo/new.swift"))
        #expect(!snapshot.canDiffAgainstHead(path: "/repo/ignored.o"))
        #expect(!snapshot.canDiffAgainstHead(path: "/repo/clean.swift"))

        #expect(snapshot.repoRelativePath(forPath: "/repo/a.swift") == "a.swift")
        #expect(snapshot.repoRelativePath(forPath: "/other/a.swift") == nil)
    }

    @Test("WordDiffEngine highlights only changed words and preserves unchanged context")
    func wordDiffHighlightsEdits() {
        let result = WordDiffEngine.diff(
            oldLine: "let count = 10 // old value",
            newLine: "let total = 42 // old value"
        )

        #expect(result.old.map(\.text).joined() == "let count = 10 // old value")
        #expect(result.new.map(\.text).joined() == "let total = 42 // old value")

        let changedOld = result.old.filter(\.isHighlighted).map(\.text)
        let changedNew = result.new.filter(\.isHighlighted).map(\.text)
        #expect(changedOld == ["count", "10"])
        #expect(changedNew == ["total", "42"])

        let unchangedOld = result.old.filter { !$0.isHighlighted }.map(\.text).joined()
        #expect(unchangedOld.contains("let "))
        #expect(unchangedOld.contains(" // old value"))
    }

    @Test("WordDiffEngine guards against oversized minified lines")
    func wordDiffOversizedFallback() {
        let oldLine = (0..<600).map { "tok\($0)" }.joined(separator: " ")
        let newLine = oldLine + " extra"
        let result = WordDiffEngine.diff(oldLine: oldLine, newLine: newLine)
        #expect(result.old == [InlineDiffSegment(text: oldLine, isHighlighted: false)])
        #expect(result.new == [InlineDiffSegment(text: newLine, isHighlighted: false)])
    }
}
