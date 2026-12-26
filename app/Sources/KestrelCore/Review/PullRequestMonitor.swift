import Foundation
import Observation

/// Opens pull requests and follows them: CI checks and merge state, every minute while a PR is open
/// (Besluiten, *CI volgen*, *Opruimen na merge*).
@MainActor @Observable
public final class PullRequestMonitor {
    public struct Status: Equatable, Sendable {
        public var info: PullRequestInfo
        public var checks: [CheckRun]
        public var checkedAt: Date
        /// The last refresh failed (offline, gh logged out); the rest is from before.
        public var error: String?

        public var summary: ChecksSummary { ChecksSummary(checks) }
    }

    /// By worktree id.
    public private(set) var statuses: [Int64: Status] = [:]
    /// What happened after a merge, by worktree id (cleaned up, or why not).
    public private(set) var mergeNotes: [Int64: String] = [:]

    /// A PR was merged: archive sessions and clean up as the worktree asks. Returns a note for the user.
    @ObservationIgnored public var onMerged: (@MainActor (Worktree, PullRequestInfo) async -> String?)?
    /// The checks of a PR turned red.
    @ObservationIgnored public var onChecksFailed: (@MainActor (Worktree, [CheckRun]) -> Void)?
    /// The branch of a worktree got a new name in *Commit en PR…*.
    @ObservationIgnored public var onBranchRenamed: (@MainActor (Worktree) -> Void)?
    @ObservationIgnored public var interval: Duration = .seconds(60)

    private let database: AppDatabase
    public let service: PullRequestService
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Set<Int64> = []

    public init(database: AppDatabase, service: PullRequestService) {
        self.database = database
        self.service = service
    }

    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Commits, pushes and opens the PR, then remembers it on the worktree and starts following it. A worktree whose
    /// PR is open (one fetched from GitHub, or made earlier) gets its new commits in that PR.
    public func create(
        _ draft: PullRequestDraft, for worktree: Worktree, cleanupAfterMerge: Bool, archiveAfterMerge: Bool,
        progress: @escaping @Sendable (PullRequestStep, PullRequestStepState) -> Void
    ) async throws -> PullRequestInfo {
        let current = worktree.id.flatMap { try? database.worktree(id: $0) } ?? worktree
        let existing = current.status == .prOpen ? current.prNumber : nil
        let id = worktree.id
        let info = try await service.create(
            draft, in: worktree.url, branch: current.branch, existing: existing,
            renamed: { [weak self] name in await self?.renamed(id, to: name) }, progress: progress)
        guard let id, var record = try database.worktree(id: id) else { return info }
        record.prNumber = info.number
        record.prUrl = info.url
        record.status = .prOpen
        record.cleanupAfterMerge = cleanupAfterMerge
        record.archiveAfterMerge = archiveAfterMerge
        try database.update(record)
        statuses[id] = Status(info: info, checks: [], checkedAt: Date())
        Task { await refresh(id) }
        return info
    }

    /// The branch got a new name before its push: the worktree keeps it, also when the push fails.
    private func renamed(_ id: Int64?, to branch: String) {
        guard let id, var record = try? database.worktree(id: id) else { return }
        record.branch = branch
        try? database.update(record)
        onBranchRenamed?(record)
    }

    /// The head commit of the pull request GitHub merged for `worktree`, so *Opruimen* can also delete its branch
    /// after a squash merge (Besluiten, *Opruimen na merge*). Nil when GitHub does not say it is merged.
    public func mergedHead(of worktree: Worktree) async -> String? {
        guard worktree.status == .merged, let id = worktree.id, let number = worktree.prNumber else { return nil }
        if let info = statuses[id]?.info, info.state == .merged, let head = info.headRefOid { return head }
        // Asked in the repo's own folder: the worktree's may be gone or broken.
        guard let repo = try? database.repo(id: worktree.repoId),
              let info = try? await service.view(number, in: repo.url), info.state == .merged else { return nil }
        return info.headRefOid
    }

    /// All worktrees with an open PR.
    public func refreshAll() async {
        let open = ((try? database.repos()) ?? []).flatMap { repo in
            ((try? database.worktrees(repoId: repo.id ?? -1)) ?? []).filter { $0.status == .prOpen && $0.prNumber != nil }
        }
        for worktree in open {
            if let id = worktree.id { await refresh(id) }
        }
    }

    public func refresh(_ worktreeId: Int64) async {
        guard !refreshing.contains(worktreeId), let worktree = try? database.worktree(id: worktreeId),
              let number = worktree.prNumber else { return }
        refreshing.insert(worktreeId)
        defer { refreshing.remove(worktreeId) }
        do {
            let folder = await ghFolder(for: worktree)
            let info = try await service.view(number, in: folder)
            let checks = try await service.checks(number, in: folder)
            let before = statuses[worktreeId]
            statuses[worktreeId] = Status(info: info, checks: checks, checkedAt: Date())
            if case .failed = ChecksSummary(checks), before.map({ ChecksSummary($0.checks) }) != ChecksSummary(checks) {
                onChecksFailed?(worktree, checks)
            }
            try await apply(info, to: worktree)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            if var status = statuses[worktreeId] {
                status.error = message
                statuses[worktreeId] = status
            } else {
                statuses[worktreeId] = Status(
                    info: PullRequestInfo(number: number, url: worktree.prUrl ?? "", state: .open), checks: [],
                    checkedAt: Date(), error: message)
            }
        }
    }

    /// Where `gh` runs for a worktree: its own folder, or the repo's when that folder is gone or no longer a worktree
    /// (a removal that failed halfway). `gh` only asks git which repository this is, and both give the same answer;
    /// in a folder that is no checkout it fails, and the merge of such a worktree would never be noticed.
    private func ghFolder(for worktree: Worktree) async -> URL {
        guard let repo = try? database.repo(id: worktree.repoId) else { return worktree.url }
        guard FileManager.default.fileExists(atPath: worktree.path),
              (try? await service.git.isWorktree(worktree.url, of: repo.url)) == true else { return repo.url }
        return worktree.url
    }

    private func apply(_ info: PullRequestInfo, to worktree: Worktree) async throws {
        guard let id = worktree.id, var record = try database.worktree(id: id) else { return }
        switch info.state {
        case .merged where record.status != .merged && record.status != .removed:
            record.status = .merged
            record.prUrl = info.url
            try database.update(record)
            if let note = await onMerged?(record, info) { mergeNotes[id] = note }
        case .closed where record.status == .prOpen:
            // Closed without merging: the worktree is just active again; the PR number stays for reference.
            record.status = .active
            try database.update(record)
        case .open where record.status == .active:
            record.status = .prOpen
            try database.update(record)
        default:
            break
        }
    }
}
