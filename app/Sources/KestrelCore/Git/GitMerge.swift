import Foundation

/// What merging two commits would do, predicted without touching a worktree.
public enum MergePrediction: Sendable, Equatable {
    case clean
    /// The files with a conflict, sorted.
    case conflicts([String])

    public var conflictedFiles: [String] {
        if case .conflicts(let files) = self { return files }
        return []
    }

    public var isClean: Bool { self == .clean }
}

/// What `merge(_:in:)` or `rebase(onto:in:)` did.
public enum MergeOutcome: Sendable, Equatable {
    /// HEAD already contained the ref.
    case upToDate
    /// The ref was merged in (fast-forward or merge commit), or the branch was rebased onto it.
    case merged
    /// It conflicted after all; the merge or rebase was aborted, so the worktree is as it was.
    case conflicted([String])
}

/// A file a branch changed, with its line counts (0 and 0 for a binary file).
public struct ChangedFile: Sendable, Hashable {
    public var path: String
    public var additions: Int
    public var deletions: Int

    public init(path: String, additions: Int, deletions: Int) {
        self.path = path
        self.additions = additions
        self.deletions = deletions
    }
}

/// Git commands for the checks of phase 5: predicting conflicts, how far behind a branch is, and merging the base
/// branch in.
extension GitService {
    /// Predicts merging `branch` into `base` with `git merge-tree --write-tree` (git 2.38 or newer). Nothing in a
    /// worktree, the index or the refs changes; only objects are written. Exit code 1 with a tree id means
    /// conflicts.
    public func mergeTree(base: String, branch: String, in repo: URL) async throws -> MergePrediction {
        let args = ["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", base, branch]
        let result = try await run(args, in: repo, timeout: .seconds(120))
        let parts = result.stdout.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        // An error (unknown ref, old git) also exits with 1, but without a tree id on stdout.
        guard result.exitCode == 0 || result.exitCode == 1, let tree = parts.first, Self.isObjectId(tree) else {
            throw GitError(command: args.joined(separator: " "), message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if result.exitCode == 0 { return .clean }
        let files = Array(Set(parts.dropFirst())).sorted()
        return .conflicts(files)
    }

    /// The number of commits on `base` that `branch` does not have.
    public func behind(branch: String, base: String, in repo: URL) async throws -> Int {
        let out = try await checked(["rev-list", "--count", "\(branch)..\(base)"], in: repo)
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// The number of commits on `branch` that `base` does not have: what a rebase onto `base` rewrites.
    public func ahead(branch: String, base: String, in repo: URL) async throws -> Int {
        try await behind(branch: base, base: branch, in: repo)
    }

    /// `git fetch <remote> <branch>`: brings `<remote>/<branch>` up to date. Touches no worktree.
    public func fetch(_ repo: URL, remote: String = "origin", branch: String) async throws {
        try await checked(["fetch", "--quiet", "--no-tags", remote, branch], in: repo, timeout: .seconds(180))
    }

    /// Moves the branch checked out at `path` forward to `ref` (`git merge --ff-only`). Throws, and changes nothing, when
    /// that needs a merge commit or would overwrite a file.
    public func fastForward(to ref: String, in path: URL) async throws {
        try await checked(["merge", "--ff-only", "--quiet", ref], in: path, timeout: .seconds(900))
    }

    /// Merges `ref` into the checkout at `path` with `git merge --no-edit`. When it conflicts after all, runs
    /// `git merge --abort` and reports the files, so the worktree is as it was. Other failures throw.
    public func merge(_ ref: String, in path: URL) async throws -> MergeOutcome {
        let before = try await headCommit(path)
        // Git hooks run as with a commit, so give them time.
        let result = try await run(["merge", "--no-edit", ref], in: path, timeout: .seconds(900),
                                   extraEnvironment: ["GIT_MERGE_AUTOEDIT": "no"])
        if result.succeeded {
            return try await headCommit(path) == before ? .upToDate : .merged
        }
        let message = [result.stderr, result.stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        guard try await refExists("MERGE_HEAD", in: path) else {
            throw GitError(command: "merge \(ref)", message: message)
        }
        let unmerged = try await checked(["-c", "core.quotePath=false", "diff", "--name-only", "--diff-filter=U", "-z"], in: path)
        let files = Array(Set(unmerged.split(separator: "\0").map(String.init))).sorted()
        try await checked(["merge", "--abort"], in: path)
        if files.isEmpty { throw GitError(command: "merge \(ref)", message: message) }
        return .conflicted(files)
    }

    /// Rebases the checkout at `path` onto `ref` with `git rebase`. When it conflicts on the way, runs
    /// `git rebase --abort` and reports the files, so the worktree is as it was. Other failures throw. Unlike a merge,
    /// `mergeTree` cannot predict this: the commits are replayed one by one.
    public func rebase(onto ref: String, in path: URL) async throws -> MergeOutcome {
        let before = try await headCommit(path)
        // Never an editor: a rebase that would ask for one should fail instead of waiting.
        let result = try await run(["rebase", ref], in: path, timeout: .seconds(900),
                                   extraEnvironment: ["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"])
        if result.succeeded {
            return try await headCommit(path) == before ? .upToDate : .merged
        }
        let message = [result.stderr, result.stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        guard try await isRebasing(path) else {
            throw GitError(command: "rebase \(ref)", message: message)
        }
        let unmerged = try await checked(["-c", "core.quotePath=false", "diff", "--name-only", "--diff-filter=U", "-z"], in: path)
        let files = Array(Set(unmerged.split(separator: "\0").map(String.init))).sorted()
        try await checked(["rebase", "--abort"], in: path)
        if files.isEmpty { throw GitError(command: "rebase \(ref)", message: message) }
        return .conflicted(files)
    }

    /// Whether a rebase stopped halfway in the checkout at `path` (its own git folder, also in a worktree).
    func isRebasing(_ path: URL) async throws -> Bool {
        for name in ["rebase-merge", "rebase-apply"] {
            let folder = try await checked(["rev-parse", "--path-format=absolute", "--git-path", name], in: path)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if FileManager.default.fileExists(atPath: folder) { return true }
        }
        return false
    }

    /// For the push after a rebase (Besluiten, *Rebase*): the commit `<remote>/<branch>` points at, when a plain push
    /// would be refused only because the branch was rewritten. That is: origin's tip is not in HEAD, yet every commit
    /// on origin that HEAD lacks has an equivalent in HEAD (`git cherry`; merge commits do not count). Nil when a
    /// plain push will do, when the branch is not on origin, or when origin has work HEAD does not have: then git
    /// should refuse the push.
    public func rewrittenRemoteTip(branch: String, remote: String = "origin", in path: URL) async throws -> String? {
        guard let tip = try await commit("refs/remotes/\(remote)/\(branch)", in: path),
              try await !isAncestor(tip, of: "HEAD", in: path) else { return nil }
        let lines = try await checked(["cherry", "HEAD", tip], in: path).split(whereSeparator: \.isNewline)
        return lines.allSatisfy { $0.hasPrefix("-") } ? tip : nil
    }

    /// A commit with the working tree of `path` as it is now: committed work plus uncommitted changes and new files
    /// that are not ignored, on top of HEAD. HEAD itself when nothing is uncommitted. Nil without commits.
    ///
    /// Built in a copy of the index (`GIT_INDEX_FILE`), so the worktree, its index and its refs stay as they are;
    /// the commit is not on any branch and git cleans it up later.
    public func snapshot(_ path: URL) async throws -> String? {
        guard let head = try await commit("HEAD", in: path) else { return nil }
        let indexPath = try await checked(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("kestrel-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        // A copy keeps git's file stat cache, so only changed files are read again.
        if FileManager.default.fileExists(atPath: indexPath) {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: indexPath), to: temp)
        }
        let env = ["GIT_INDEX_FILE": temp.path]
        if !FileManager.default.fileExists(atPath: temp.path) {
            try await checked(["read-tree", "HEAD"], in: path, extraEnvironment: env)
        }
        try await checked(["add", "-A", "--", "."], in: path, timeout: .seconds(300), extraEnvironment: env)
        let tree = try await checked(["write-tree"], in: path, extraEnvironment: env).trimmingCharacters(in: .whitespacesAndNewlines)
        let headTree = try await checked(["rev-parse", "HEAD^{tree}"], in: path).trimmingCharacters(in: .whitespacesAndNewlines)
        if tree == headTree { return head }
        // A fixed identity: the user's may be missing, and this commit never ends up on a branch.
        let identity = [
            "GIT_AUTHOR_NAME": "Kestrel", "GIT_AUTHOR_EMAIL": "kestrel@localhost",
            "GIT_COMMITTER_NAME": "Kestrel", "GIT_COMMITTER_EMAIL": "kestrel@localhost",
        ]
        return try await checked(["commit-tree", tree, "-p", head, "-m", "Kestrel snapshot"], in: path, extraEnvironment: identity)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The files `commit` changed since its merge base with `base` (`git diff base...commit`), with line counts.
    /// Renames count as a deletion and an addition, so both paths are in the list.
    public func changedFiles(base: String, commit: String, in repo: URL) async throws -> [ChangedFile] {
        let out = try await checked(
            ["-c", "core.quotePath=false", "diff", "--numstat", "--no-renames", "--no-ext-diff", "-z", "\(base)...\(commit)"],
            in: repo, timeout: .seconds(120))
        return Self.parseNumstat(out)
    }

    // MARK: Parsing

    static func isObjectId(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }

    /// Parses `git diff --numstat -z` without renames: "<added>\t<deleted>\t<path>\0" per file, "-" for binary.
    static func parseNumstat(_ text: String) -> [ChangedFile] {
        text.split(separator: "\0").compactMap { record in
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, !fields[2].isEmpty else { return nil }
            return ChangedFile(path: String(fields[2]), additions: Int(fields[0]) ?? 0, deletions: Int(fields[1]) ?? 0)
        }
    }
}
