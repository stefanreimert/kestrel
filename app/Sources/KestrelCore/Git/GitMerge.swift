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

/// What `merge(_:in:)` did.
public enum MergeOutcome: Sendable, Equatable {
    /// HEAD already contained the ref.
    case upToDate
    /// The ref was merged in (fast-forward or merge commit).
    case merged
    /// It conflicted after all; the merge was aborted, so the worktree is as it was.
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

/// Git commands for the conflict overview (SPEC, "Conflictoverzicht"): predicting conflicts, how far behind a branch is, and
/// merging the base branch in.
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

    /// `git fetch <remote> <branch>`: brings `<remote>/<branch>` up to date. Touches no worktree.
    public func fetch(_ repo: URL, remote: String = "origin", branch: String) async throws {
        try await checked(["fetch", "--quiet", "--no-tags", remote, branch], in: repo, timeout: .seconds(180))
    }

    /// The best common ancestor of two commits, or nil when they have none.
    public func mergeBase(_ a: String, _ b: String, in repo: URL) async throws -> String? {
        let result = try await run(["merge-base", a, b], in: repo)
        let base = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.succeeded && !base.isEmpty ? base : nil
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

    /// The names of the files directly in `folder` at `ref` (for numbered items with one file each).
    public func fileNames(in folder: String, at ref: String, in repo: URL) async throws -> [String] {
        let trimmed = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let result = try await run(["ls-tree", "--name-only", "-z", "\(ref):\(trimmed)"], in: repo)
        guard result.succeeded else { return [] }
        return result.stdout.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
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
