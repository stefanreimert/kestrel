import Foundation

public struct GitError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public var command: String
    public var message: String

    public var description: String {
        message.isEmpty ? localized("git \(command) is mislukt") : message
    }

    public var errorDescription: String? { description }
}

/// One entry of `git worktree list --porcelain`.
public struct GitWorktreeEntry: Sendable, Equatable {
    public var path: String
    public var head: String?
    /// Short branch name, e.g. `feat/x`; nil when detached.
    public var branch: String?
    public var isBare = false
    public var isDetached = false
    public var isLocked = false
    public var isPrunable = false
}

/// Working-tree status of a checkout.
public struct GitStatus: Sendable, Equatable {
    /// Files with staged or unstaged changes, plus untracked files.
    public var changedFiles: Int
    public var untrackedFiles: Int
    /// Commits on HEAD that are not on the compared ref.
    public var ahead: Int
    /// Commits on the compared ref that are not on HEAD.
    public var behind: Int

    public var isClean: Bool { changedFiles == 0 }

    public init(changedFiles: Int, untrackedFiles: Int, ahead: Int, behind: Int) {
        self.changedFiles = changedFiles
        self.untrackedFiles = untrackedFiles
        self.ahead = ahead
        self.behind = behind
    }
}

/// Thin wrapper around the `git` command line.
public struct GitService: Sendable {
    public let git: URL
    public var runner = ProcessRunner()

    public init(git: URL) {
        self.git = git
    }

    /// Environment for git: never prompt for credentials, so a fetch fails instead of hanging.
    public static func environment(base: [String: String] = ProcessEnvironment.base()) -> [String: String] {
        var env = base
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
        return env
    }

    func run(
        _ args: [String], in dir: URL, timeout: Duration? = .seconds(120), extraEnvironment: [String: String] = [:]
    ) async throws -> CommandResult {
        let env = Self.environment().merging(extraEnvironment) { _, new in new }
        return try await runner.run(git, ["-C", dir.path] + args, environment: env, timeout: timeout)
    }

    @discardableResult
    func checked(
        _ args: [String], in dir: URL, timeout: Duration? = .seconds(120), extraEnvironment: [String: String] = [:]
    ) async throws -> String {
        let result = try await run(args, in: dir, timeout: timeout, extraEnvironment: extraEnvironment)
        guard result.succeeded else {
            throw GitError(command: args.joined(separator: " "), message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.stdout
    }

    // MARK: Repository facts

    /// The top-level folder of the repository that contains `path`.
    public func repoRoot(of path: URL) async throws -> URL {
        let out = try await checked(["rev-parse", "--show-toplevel"], in: path)
        return URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
    }

    public func remoteURL(_ repo: URL, remote: String = "origin") async throws -> String? {
        let result = try await run(["remote", "get-url", remote], in: repo)
        guard result.succeeded else { return nil }
        let url = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    /// The default branch: `origin/HEAD` when known, else the current branch, else `main`.
    public func defaultBranch(_ repo: URL) async throws -> String {
        let head = try await run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: repo)
        if head.succeeded {
            let ref = head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if ref.hasPrefix("origin/") { return String(ref.dropFirst("origin/".count)) }
        }
        let current = try await run(["branch", "--show-current"], in: repo)
        let name = current.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "main" : name
    }

    /// The branch that is checked out in `path`; nil on a detached HEAD.
    public func currentBranch(_ path: URL) async throws -> String? {
        let name = try await run(["branch", "--show-current"], in: path).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    public func refExists(_ ref: String, in repo: URL) async throws -> Bool {
        try await run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"], in: repo).succeeded
    }

    /// Whether `path` is a file in `folder` that git does not have, ignored or not: then the repo did not bring it along.
    /// False also when git cannot tell. In any case, as that makes no difference on most Macs.
    public func isUntracked(_ path: String, in folder: URL) async -> Bool {
        let args = ["ls-files", "-t", "--cached", "--others", "--", ":(icase)" + path]
        let result = try? await run(args, in: folder, timeout: .seconds(10))
        return result?.succeeded == true && result?.stdout == "? \(path)\n"
    }

    /// Whether `name` is a valid new branch name.
    public func isValidBranchName(_ name: String, in repo: URL) async throws -> Bool {
        guard !name.isEmpty, !name.hasPrefix("-") else { return false }
        return try await run(["check-ref-format", "--branch", name], in: repo).succeeded
    }

    public func branchExists(_ name: String, in repo: URL) async throws -> Bool {
        try await refExists("refs/heads/" + name, in: repo)
    }

    /// Whether origin has the branch now (`git ls-remote`, so it asks origin itself). Throws when origin cannot be
    /// reached.
    public func remoteBranchExists(_ name: String, remote: String = "origin", in repo: URL) async throws -> Bool {
        let args = ["ls-remote", "--exit-code", "--heads", remote, "refs/heads/" + name]
        let result = try await run(args, in: repo, timeout: .seconds(60))
        if result.succeeded { return true }
        if result.exitCode == 2, !result.timedOut { return false }
        throw GitError(command: args.joined(separator: " "), message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Renames the branch checked out in `worktree` (`git branch -m`).
    public func renameBranch(_ name: String, to newName: String, in worktree: URL) async throws {
        try await checked(["branch", "-m", name, newName], in: worktree)
    }

    /// The local branches, newest commit first.
    public func localBranches(_ repo: URL) async throws -> [String] {
        let out = try await checked(["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads/"],
                                    in: repo)
        return out.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    // MARK: Network

    public func fetch(_ repo: URL, remote: String = "origin") async throws {
        try await checked(["fetch", "--prune", "--quiet", remote], in: repo, timeout: .seconds(180))
    }

    /// Fetches branches and all tags. No `--prune`: with `--tags` that would also delete local tags.
    public func fetchTags(_ repo: URL, remote: String = "origin") async throws {
        try await checked(["fetch", "--tags", "--quiet", remote], in: repo, timeout: .seconds(180))
    }

    // MARK: Refs and history

    /// Tag names matching a glob such as `v*`.
    public func tags(matching pattern: String, in repo: URL) async throws -> [String] {
        try await checked(["tag", "--list", pattern], in: repo)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The files git tracks in the checkout, relative to its root (`git ls-files`).
    public func trackedFiles(_ repo: URL) async throws -> [String] {
        let out = try await checked(["ls-files", "-z"], in: repo)
        return out.split(separator: "\0").map(String.init)
    }

    /// Tracked files and new files that git does not ignore. A nested checkout shows as a folder ("sub/").
    public func listedFiles(_ folder: URL) async throws -> [String] {
        let out = try await checked(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: folder,
                                    timeout: .seconds(30))
        return out.split(separator: "\0").map(String.init)
    }

    /// What git ignores. A folder that is ignored as a whole is one entry, ending in "/".
    public func ignoredEntries(_ folder: URL) async throws -> [String] {
        let out = try await checked(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
                                    in: folder, timeout: .seconds(30))
        return out.split(separator: "\0").map(String.init)
    }

    /// The full commit hash `ref` points at, or nil when it does not exist.
    public func commit(_ ref: String, in repo: URL) async throws -> String? {
        let result = try await run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"], in: repo)
        guard result.succeeded else { return nil }
        let hash = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? nil : hash
    }

    /// The contents of `path` at `ref`, or nil when the file is not there.
    public func show(_ path: String, at ref: String, in repo: URL) async throws -> String? {
        let result = try await run(["show", "\(ref):\(path)"], in: repo)
        return result.succeeded ? result.stdout : nil
    }

    /// Whether `ancestor` is reachable from `descendant` (a commit counts as its own ancestor).
    public func isAncestor(_ ancestor: String, of descendant: String, in repo: URL) async throws -> Bool {
        try await run(["merge-base", "--is-ancestor", ancestor, descendant], in: repo).succeeded
    }

    /// The number of commits in `to` that are not in `from`.
    public func commitCount(from: String, to: String, in repo: URL) async throws -> Int? {
        let result = try await run(["rev-list", "--count", "\(from)..\(to)"], in: repo)
        guard result.succeeded else { return nil }
        return Int(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The subjects of the newest commits in HEAD that are not in `base`, newest first; nil when `base` is unknown.
    public func commitSubjects(since base: String, in path: URL, limit: Int) async throws -> [String]? {
        let result = try await run(["log", "--format=%s", "-n", String(limit), "\(base)..HEAD", "--"], in: path)
        guard result.succeeded else { return nil }
        return result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// The files HEAD changed since it split off `base` (`base...HEAD`); nil when `base` is unknown.
    public func filesChanged(since base: String, in path: URL) async throws -> [String]? {
        let result = try await run(["diff", "--name-only", "\(base)...HEAD", "--"], in: path)
        guard result.succeeded else { return nil }
        return result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Removes a worktree Kestrel made for itself (such as an update build), changes and all.
    public func forceRemoveWorktree(repo: URL, path: URL) async throws {
        try await checked(["worktree", "remove", "--force", path.path], in: repo)
    }

    // MARK: Worktrees

    public func addWorktree(repo: URL, path: URL, newBranch: String, startPoint: String) async throws {
        try await checked(["worktree", "add", "-b", newBranch, path.path, startPoint], in: repo)
    }

    /// Adds a worktree for a branch that already exists locally.
    public func addWorktree(repo: URL, path: URL, existingBranch: String) async throws {
        try await checked(["worktree", "add", path.path, existingBranch], in: repo)
    }

    /// Forgets worktrees whose folder no longer exists.
    public func pruneWorktrees(_ repo: URL) async throws {
        try await checked(["worktree", "prune"], in: repo)
    }

    public func headCommit(_ path: URL) async throws -> String {
        try await checked(["rev-parse", "HEAD"], in: path).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func listWorktrees(_ repo: URL) async throws -> [GitWorktreeEntry] {
        let out = try await checked(["worktree", "list", "--porcelain"], in: repo)
        return Self.parseWorktreeList(out)
    }

    /// Removes a worktree. Git itself refuses when the worktree has changes or untracked files; we never force.
    public func removeWorktree(repo: URL, path: URL) async throws {
        try await checked(["worktree", "remove", path.path], in: repo)
    }

    /// Whether git still has `path` as a worktree of `repo`. Git lets go of a worktree as soon as it starts deleting
    /// the folder, also when it cannot finish that: then the folder stays and git no longer knows it.
    public func isWorktree(_ path: URL, of repo: URL) async throws -> Bool {
        let wanted = path.resolvingSymlinksInPath().path
        return try await listWorktrees(repo).contains { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == wanted }
    }

    /// Git's own check before it removes a worktree: nothing modified or untracked, submodules included.
    public func hasNothingUncommitted(_ path: URL) async throws -> Bool {
        try await checked(["status", "--porcelain", "--ignore-submodules=none"], in: path).isEmpty
    }

    /// Deletes a local branch only when it is fully merged (`git branch -d`).
    /// Returns false (and keeps the branch) when git refuses.
    @discardableResult
    public func deleteMergedBranch(_ name: String, in repo: URL) async throws -> Bool {
        try await run(["branch", "-d", name], in: repo).succeeded
    }

    /// Deletes a branch that git does not see as merged (after a squash merge on GitHub), but only when its tip is
    /// exactly `commit`, the head of the merged pull request: nothing that was not merged gets lost.
    public func deleteBranch(_ name: String, ifAt commit: String, in repo: URL) async throws -> Bool {
        let tip = try await run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)^{commit}"], in: repo)
        guard tip.succeeded, tip.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == commit else { return false }
        return try await run(["branch", "-D", name], in: repo).succeeded
    }

    /// Deletes a local branch whether or not it is merged (`git branch -D`), for *Verwijderen* after the user
    /// confirmed. A branch that is already gone counts as deleted.
    public func deleteBranchEvenIfUnmerged(_ name: String, in repo: URL) async throws {
        guard try await branchExists(name, in: repo) else { return }
        try await checked(["branch", "-D", name], in: repo)
    }

    /// The commits of a local branch that no other ref has: no other branch, remote-tracking branch, tag or stash.
    /// They are lost when the branch is deleted. `--single-worktree`, because `--all` would otherwise count the HEAD
    /// of the branch's own worktree as another ref (NOTES, *Commits alleen op één branch*). 0 when the branch is gone.
    public func commitsOnlyOn(_ branch: String, in repo: URL) async throws -> Int {
        guard try await branchExists(branch, in: repo) else { return 0 }
        let ref = "refs/heads/" + branch
        let out = try await checked(
            ["rev-list", "--count", ref, "--not", "--single-worktree", "--exclude=\(ref)", "--all"], in: repo)
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// The git folder of a checkout; for a worktree the folder under the repo's `.git/worktrees/` with its HEAD
    /// and index.
    public func gitDirectory(_ path: URL) async throws -> URL {
        let out = try await checked(["rev-parse", "--absolute-git-dir"], in: path)
        return URL(fileURLWithPath: out.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
    }

    // MARK: Status

    /// Status of the checkout at `path`, with ahead/behind against `compareRef` when it exists.
    public func status(_ path: URL, compareRef: String?) async throws -> GitStatus {
        let out = try await checked(["status", "--porcelain=v2", "--untracked-files=normal"], in: path)
        let (changed, untracked) = Self.countStatus(out)
        var ahead = 0
        var behind = 0
        if let compareRef, try await refExists(compareRef, in: path) {
            let counts = try await checked(["rev-list", "--left-right", "--count", "\(compareRef)...HEAD"], in: path)
            (behind, ahead) = Self.parseLeftRight(counts)
        }
        return GitStatus(changedFiles: changed, untrackedFiles: untracked, ahead: ahead, behind: behind)
    }

    /// Puts the uncommitted changes, untracked files too, in the repo's stash (shared by all its worktrees).
    public func stash(_ path: URL, message: String) async throws {
        try await checked(["stash", "push", "--include-untracked", "-m", message], in: path)
    }

    /// The uncommitted changes as git shows them short: `M src/a.ts`, `?? src/b.ts`.
    public func changedPaths(_ path: URL) async throws -> [String] {
        let out = try await checked(["status", "--porcelain=v1", "--untracked-files=normal"], in: path)
        return out.split(separator: "\n").compactMap { line in
            guard line.count > 3 else { return nil }
            let code = line.prefix(2).trimmingCharacters(in: .whitespaces)
            return "\(code) \(line.dropFirst(3))"
        }
    }

    public func hasUncommittedChanges(_ path: URL) async throws -> Bool {
        let out = try await checked(["status", "--porcelain=v2", "--untracked-files=normal"], in: path)
        return Self.countStatus(out).changed > 0
    }

    // MARK: Parsing

    static func parseWorktreeList(_ text: String) -> [GitWorktreeEntry] {
        var entries: [GitWorktreeEntry] = []
        var current: GitWorktreeEntry?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty {
                if let c = current { entries.append(c) }
                current = nil
                continue
            }
            if line.hasPrefix("worktree ") {
                if let c = current { entries.append(c) }
                current = GitWorktreeEntry(path: String(line.dropFirst("worktree ".count)))
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                current?.branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "bare" {
                current?.isBare = true
            } else if line == "detached" {
                current?.isDetached = true
            } else if line.hasPrefix("locked") {
                current?.isLocked = true
            } else if line.hasPrefix("prunable") {
                current?.isPrunable = true
            }
        }
        if let c = current { entries.append(c) }
        return entries
    }

    /// Counts changed entries (including untracked) and untracked entries in `status --porcelain=v2` output.
    static func countStatus(_ text: String) -> (changed: Int, untracked: Int) {
        var changed = 0
        var untracked = 0
        for line in text.split(separator: "\n") {
            guard let first = line.first else { continue }
            switch first {
            case "1", "2", "u":
                changed += 1
            case "?":
                changed += 1
                untracked += 1
            default:
                continue // "#" headers and "!" ignored files
            }
        }
        return (changed, untracked)
    }

    /// Parses `rev-list --left-right --count` output: "<left>\t<right>".
    static func parseLeftRight(_ text: String) -> (left: Int, right: Int) {
        let parts = text.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
        guard parts.count >= 2, let l = Int(parts[0]), let r = Int(parts[1]) else { return (0, 0) }
        return (l, r)
    }
}
