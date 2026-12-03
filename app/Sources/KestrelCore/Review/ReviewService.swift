import Foundation

/// All changes in a worktree for review: what a pull request would contain plus what is not committed yet.
public struct WorktreeChanges: Equatable, Sendable {
    public var files: [FileDiff]
    /// The commit the diff is taken against (the merge base with the base branch).
    public var base: String?

    public init(files: [FileDiff], base: String?) {
        self.files = files
        self.base = base
    }

    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var deletions: Int { files.reduce(0) { $0 + $1.deletions } }
    public var isEmpty: Bool { files.isEmpty }
}

/// Reads the diff of a worktree (SPEC, "Diff": `git diff` staged + unstaged per file).
///
/// The diff is taken from the merge base of HEAD and the base branch to the working tree, so commits Claude already
/// made on the branch are in it too, like on GitHub. Untracked files count as added.
public struct ReviewService: Sendable {
    public let git: GitService
    /// Untracked files larger than this are listed but not shown.
    public var maxUntrackedBytes = 1_000_000

    public init(git: GitService) {
        self.git = git
    }

    public func changes(in worktree: URL, baseBranch: String?, baseCommit: String?, ignoreWhitespace: Bool = false) async throws -> WorktreeChanges {
        let base = try await diffBase(in: worktree, baseBranch: baseBranch, baseCommit: baseCommit)
        var args = [
            "-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/", "-M",
        ]
        if ignoreWhitespace { args.append("-w") }
        if let base { args.append(base) }
        args.append("--")
        let out = try await git.checked(args, in: worktree, timeout: .seconds(60))
        var files = UnifiedDiff.parse(out)
        files += try await untrackedFiles(in: worktree)
        return WorktreeChanges(files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, base: base)
    }

    /// Merge base of HEAD with the base branch (preferring `origin/<branch>`), else the commit the worktree started
    /// at, else HEAD. Nil when the repository has no commits.
    func diffBase(in worktree: URL, baseBranch: String?, baseCommit: String?) async throws -> String? {
        guard let head = try await git.commit("HEAD", in: worktree) else { return nil }
        if let baseBranch, !baseBranch.isEmpty {
            for ref in ["origin/\(baseBranch)", baseBranch] where try await git.refExists(ref, in: worktree) {
                let result = try await git.run(["merge-base", "HEAD", ref], in: worktree)
                let base = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.succeeded, !base.isEmpty { return base }
            }
        }
        if let baseCommit, try await git.commit(baseCommit, in: worktree) != nil { return baseCommit }
        return head
    }

    private func untrackedFiles(in worktree: URL) async throws -> [FileDiff] {
        let out = try await git.checked(["ls-files", "--others", "--exclude-standard", "-z"], in: worktree)
        return out.split(separator: "\0").map(String.init).filter { !$0.isEmpty }.map { path in
            untracked(path, at: worktree.appendingPathComponent(path))
        }
    }

    private func untracked(_ path: String, at url: URL) -> FileDiff {
        var file = FileDiff(oldPath: nil, newPath: path, change: .added, isUntracked: true)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= maxUntrackedBytes else {
            file.isTooLarge = true
            return file
        }
        guard let data = try? Data(contentsOf: url) else { return file }
        if data.prefix(8000).contains(0) {
            file.isBinary = true
            return file
        }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return file }
        var lines = text.components(separatedBy: "\n")
        let endsWithNewline = lines.last == ""
        if endsWithNewline { lines.removeLast() }
        var hunkLines = lines.enumerated().map { index, line in
            DiffLine(kind: .added, text: line, oldLine: nil, newLine: index + 1)
        }
        if !endsWithNewline {
            hunkLines.append(DiffLine(kind: .noNewline, text: "No newline at end of file", oldLine: nil, newLine: nil))
        }
        file.hunks = [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: lines.count, section: "", lines: hunkLines)]
        return file
    }
}
