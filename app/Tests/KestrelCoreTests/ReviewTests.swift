import CryptoKit
import Foundation
import GRDB
import Testing
@testable import KestrelCore

@Suite struct UnifiedDiffTests {
    @Test func parsesAModifiedFile() {
        let text = """
        diff --git a/src/Form.tsx b/src/Form.tsx
        index 1111111..2222222 100644
        --- a/src/Form.tsx
        +++ b/src/Form.tsx
        @@ -1,4 +1,5 @@ export function CheckoutForm
        -import { useState } from 'react';
        +import { useForm } from 'react-hook-form';
        +import { z } from 'zod';

         export function CheckoutForm() {
        --- a SQL comment that was removed
        @@ -10,2 +11,2 @@
         a
        -b
        +c
        \\ No newline at end of file

        """
        let files = UnifiedDiff.parse(text)
        #expect(files.count == 1)
        let file = files[0]
        #expect(file.path == "src/Form.tsx")
        #expect(file.change == .modified)
        #expect(file.hunks.count == 2)
        #expect(file.hunks[0].section == "export function CheckoutForm")
        #expect(file.additions == 3)
        #expect(file.deletions == 3)
        let first = file.hunks[0].lines
        #expect(first[0] == DiffLine(kind: .removed, text: "import { useState } from 'react';", oldLine: 1, newLine: nil))
        #expect(first[1] == DiffLine(kind: .added, text: "import { useForm } from 'react-hook-form';", oldLine: nil, newLine: 1))
        #expect(first[3] == DiffLine(kind: .context, text: "", oldLine: 2, newLine: 3))
        #expect(first[5] == DiffLine(kind: .removed, text: "-- a SQL comment that was removed", oldLine: 4, newLine: nil))
        let second = file.hunks[1].lines
        #expect(second.map(\.kind) == [.context, .removed, .added, .noNewline])
        #expect(second[2].newLine == 12)
    }

    @Test func emptyDiff() {
        #expect(UnifiedDiff.parse("").isEmpty)
        #expect(UnifiedDiff.parse("\n").isEmpty)
    }

    @Test func headerPaths() {
        #expect(UnifiedDiff.gitHeaderPaths("a/x y.txt b/x y.txt") == ("x y.txt", "x y.txt"))
        #expect(UnifiedDiff.gitHeaderPaths("\"a/caf\\303\\251.txt\" \"b/caf\\303\\251.txt\"") == ("café.txt", "café.txt"))
        #expect(UnifiedDiff.filePath("a/x y.txt\t", prefix: "a/") == "x y.txt")
        #expect(UnifiedDiff.filePath("/dev/null", prefix: "a/") == nil)
        #expect(UnifiedDiff.unquote("\"tab\\there \\\"q\\\"\"") == "tab\there \"q\"")
    }

    /// The real thing: every kind of change from git itself.
    @Test func parsesRealGitOutput() async throws {
        let dir = try TempDir()
        let repo = dir.url
        try await TestTools.git(["init", "-q", "-b", "main"], in: repo)
        try dir.file("keep.txt", "one\ntwo\nthree\n")
        try dir.file("gone.txt", "bye\n")
        try dir.file("old name.txt", (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n")
        try Data([0, 1, 2, 3]).write(to: repo.appendingPathComponent("image.bin"))
        try dir.file("script.sh", "echo hi\n")
        try await TestTools.git(["add", "-A"], in: repo)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "init"], in: repo)

        try dir.file("keep.txt", "one\n2\nthree\nfour")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("gone.txt"))
        try FileManager.default.moveItem(at: repo.appendingPathComponent("old name.txt"), to: repo.appendingPathComponent("new name.txt"))
        try Data([0, 9, 9]).write(to: repo.appendingPathComponent("image.bin"))
        try dir.file("café.md", "# hoi\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appendingPathComponent("script.sh").path)
        try await TestTools.git(["add", "-A"], in: repo)

        let out = try await TestTools.git(
            ["-c", "core.quotePath=true", "diff", "--cached", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "-M"], in: repo)
        let files = Dictionary(uniqueKeysWithValues: UnifiedDiff.parse(out).map { ($0.path, $0) })

        #expect(files["keep.txt"]?.change == .modified)
        #expect(files["keep.txt"]?.additions == 2)
        #expect(files["keep.txt"]?.deletions == 1)
        #expect(files["keep.txt"]?.hunks.first?.lines.last?.kind == .noNewline)
        #expect(files["gone.txt"]?.change == .deleted)
        #expect(files["gone.txt"]?.oldPath == "gone.txt")
        #expect(files["gone.txt"]?.deletions == 1)
        #expect(files["new name.txt"]?.change == .renamed)
        #expect(files["new name.txt"]?.oldPath == "old name.txt")
        #expect(files["new name.txt"]?.hunks.isEmpty == true)
        #expect(files["image.bin"]?.isBinary == true)
        #expect(files["café.md"]?.change == .added)
        #expect(files["café.md"]?.additions == 1)
        #expect(files["script.sh"]?.modeChange == "100644 → 100755")
        #expect(files.count == 6)
    }
}

@Suite struct ReviewServiceTests {
    let service = ReviewService(git: TestTools.gitService)

    @Test func showsCommittedUncommittedAndUntrackedChangesAgainstTheBase() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: ["README.md": "# demo\n", "a.txt": "a\n"])
        let base = try await TestTools.git(["rev-parse", "HEAD"], in: checkout).trimmingCharacters(in: .whitespacesAndNewlines)
        try await TestTools.git(["checkout", "-q", "-b", "feat/x"], in: checkout)
        try "a\nb\n".write(to: checkout.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-qam", "Claude committed"], in: checkout)
        try "# demo  \n".write(to: checkout.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "new\n".write(to: checkout.appendingPathComponent("new file.txt"), atomically: true, encoding: .utf8)

        let changes = try await service.changes(in: checkout, baseBranch: "main", baseCommit: base)
        #expect(changes.base == base)
        #expect(changes.files.map(\.path) == ["a.txt", "new file.txt", "README.md"])
        #expect(changes.files[1].isUntracked)
        #expect(changes.files[1].hunks.first?.lines.first?.text == "new")
        #expect(changes.additions == 3)
        #expect(changes.deletions == 1)

        let ignoring = try await service.changes(in: checkout, baseBranch: "main", baseCommit: base, ignoreWhitespace: true)
        #expect(ignoring.files.map(\.path) == ["a.txt", "new file.txt"])
    }

    @Test func noChanges() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        let changes = try await service.changes(in: checkout, baseBranch: "main", baseCommit: nil)
        #expect(changes.isEmpty)
    }

    @Test func binaryAndLargeUntrackedFiles() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try Data([0, 1, 2]).write(to: checkout.appendingPathComponent("blob.bin"))
        try Data(repeating: 65, count: 2_000).write(to: checkout.appendingPathComponent("big.txt"))
        var small = service
        small.maxUntrackedBytes = 1_000
        let changes = try await small.changes(in: checkout, baseBranch: "main", baseCommit: nil)
        let files = Dictionary(uniqueKeysWithValues: changes.files.map { ($0.path, $0) })
        #expect(files["blob.bin"]?.isBinary == true)
        #expect(files["big.txt"]?.isTooLarge == true)
    }

    @Test func fingerprintFollowsTheDiff() {
        let a = FileDiff(oldPath: "x", newPath: "x", change: .modified, hunks: [
            DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, section: "", lines: [DiffLine(kind: .added, text: "a", oldLine: nil, newLine: 1)]),
        ])
        var b = a
        #expect(a.fingerprint == b.fingerprint)
        b.hunks[0].lines[0].text = "b"
        #expect(a.fingerprint != b.fingerprint)
    }

    /// The fingerprint is stored with *Bekeken*: a faster way to compute it must give the same value as before.
    @Test func fingerprintIsTheSameAsBefore() {
        let lines = [
            DiffLine(kind: .context, text: "café ☕️", oldLine: 1, newLine: 1),
            DiffLine(kind: .removed, text: "", oldLine: 2, newLine: nil),
            DiffLine(kind: .added, text: "\tlet x = \"y\"", oldLine: nil, newLine: 2),
            DiffLine(kind: .noNewline, text: "No newline at end of file", oldLine: nil, newLine: nil),
        ]
        // More than one buffer of hashed bytes.
        let long = (1...3_000).map { DiffLine(kind: .added, text: "line \($0) of a long file", oldLine: nil, newLine: $0) }
        let files = [
            FileDiff(oldPath: "old name.txt", newPath: "new name.txt", change: .renamed, modeChange: "100644 → 100755"),
            FileDiff(oldPath: "a.swift", newPath: "a.swift", change: .modified, hunks: [
                DiffHunk(oldStart: 1, oldCount: 2, newStart: 1, newCount: 2, section: "func f()", lines: lines),
                DiffHunk(oldStart: 10, oldCount: 0, newStart: 10, newCount: 3_000, section: "", lines: long),
            ]),
            FileDiff(oldPath: nil, newPath: "blob.bin", change: .added, isBinary: true),
        ]
        for file in files {
            // As it was computed up to 0.24.
            var hasher = SHA256()
            hasher.update(data: Data("\(file.change.rawValue)|\(file.oldPath ?? "")|\(file.newPath ?? "")|\(file.isBinary)|\(file.modeChange ?? "")\n".utf8))
            for hunk in file.hunks {
                hasher.update(data: Data(hunk.header.utf8))
                for line in hunk.lines { hasher.update(data: Data("\(line.kind)\(line.text)\n".utf8)) }
            }
            let before = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            #expect(file.fingerprint == before, "\(file.path)")
        }
    }

    @Test func changesKnowTheirFingerprintsAndCounts() {
        func file(_ path: String, _ texts: [String], kind: DiffLine.Kind = .added) -> FileDiff {
            FileDiff(oldPath: path, newPath: path, change: .modified, hunks: [
                DiffHunk(oldStart: 1, oldCount: 0, newStart: 1, newCount: texts.count, section: "",
                         lines: texts.map { DiffLine(kind: kind, text: $0, oldLine: nil, newLine: 1) }),
            ])
        }
        let a = file("a.txt", ["x", "y"])
        let b = file("b.txt", ["z"], kind: .removed)
        let changes = WorktreeChanges(files: [a, b], base: "abc")
        #expect(changes.fingerprints == ["a.txt": a.fingerprint, "b.txt": b.fingerprint])
        #expect(changes.additions == 2)
        #expect(changes.deletions == 1)

        // A path twice (deleted on the branch, back as an untracked file) has no one fingerprint.
        let twice = WorktreeChanges(files: [a, file("a.txt", ["other"]), b], base: nil)
        #expect(twice.fingerprints == ["b.txt": b.fingerprint])
    }
}

@Suite struct ReviewCommentTests {
    @Test func messageForClaude() {
        let comments = [
            ReviewComment(worktreeId: 1, path: "src/Form.test.tsx", line: 41, side: .new, lineText: "  it('postcode')", text: "Test ook een lege postcode"),
            ReviewComment(worktreeId: 1, path: "src/Form.tsx", line: 14, side: .new, lineText: "<PriceSummary total={total.toFixed(2)} />",
                          text: "Gebruik formatPrice()\nvoor de NL-komma"),
            ReviewComment(worktreeId: 1, path: "src/Form.tsx", line: 5, side: .old, lineText: "const [values] = `x`", text: "Waarom weg?"),
        ]
        let message = ReviewComment.message(for: comments)
        #expect(message == """
        Opmerkingen bij de review van je wijzigingen:

        - `src/Form.test.tsx`, regel 41: `it('postcode')`
          Test ook een lege postcode
        - `src/Form.tsx`, regel 5 (verwijderd): `const [values] = 'x'`
          Waarom weg?
        - `src/Form.tsx`, regel 14: `<PriceSummary total={total.toFixed(2)} />`
          Gebruik formatPrice()
          voor de NL-komma

        Verwerk ze in de code.
        """)
        #expect(comments[1].location == "Form.tsx:14")
        #expect(comments[2].location == "Form.tsx:-5")
    }

    @Test func storesCommentsAndReviewedFiles() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w", portRangeStart: 3000, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/x", branch: "x", baseBranch: "main", port: nil))
        let wid = worktree.id!
        #expect(worktree.cleanupAfterMerge && worktree.archiveAfterMerge)

        let first = try db.insert(ReviewComment(worktreeId: wid, path: "a", line: 1, side: .new, lineText: "x", text: "één"))
        _ = try db.insert(ReviewComment(worktreeId: wid, path: "b", line: 2, side: .old, lineText: "y", text: "twee"))
        #expect(try db.openComments(worktreeId: wid).map(\.text) == ["één", "twee"])
        try db.markSent([first.id!])
        #expect(try db.openComments(worktreeId: wid).map(\.text) == ["twee"])

        try db.setReviewed(worktreeId: wid, path: "a", fingerprint: "f1")
        try db.setReviewed(worktreeId: wid, path: "a", fingerprint: "f2")
        try db.setReviewed(worktreeId: wid, path: "b", fingerprint: "f3")
        #expect(try db.reviewedFiles(worktreeId: wid) == ["a": "f2", "b": "f3"])
        try db.setReviewed(worktreeId: wid, path: "b", fingerprint: nil)
        #expect(try db.reviewedFiles(worktreeId: wid) == ["a": "f2"])
    }
}
