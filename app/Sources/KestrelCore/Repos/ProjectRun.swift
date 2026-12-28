import CryptoKit
import Foundation

/// What *Starten* of *Project draaien* did with the repo's own folder before the start (Besluiten, *Project draaien*).
/// It only moves forward, and only a clean folder on the default branch; anything else stays as it is and starts so.
public enum CheckoutUpdate: Sendable, Equatable {
    /// It had everything of the default branch already.
    case current
    case updated(commits: Int)
    case kept(Reason)

    public enum Reason: Sendable, Equatable {
        case noRemote
        /// Another branch is checked out; nil on a detached HEAD.
        case otherBranch(String?)
        case uncommitted(files: Int)
        /// Commits that origin does not have, while origin has others.
        case ownCommits(Int)
        /// Git could not do it, e.g. without a connection.
        case failed(String)
    }

    /// The line under *Project draaien*; `branch` is the repo's default branch.
    public func note(branch: String) -> String {
        switch self {
        case .current:
            localized("Je map heeft de nieuwste \(branch).")
        case .updated(commits: 1):
            localized("Je map is bijgewerkt met 1 commit van \(branch).")
        case .updated(let commits):
            localized("Je map is bijgewerkt met \(commits) commits van \(branch).")
        case .kept(.noRemote):
            localized("Je map is niet bijgewerkt: deze repo heeft geen origin.")
        case .kept(.otherBranch(let name?)):
            localized("Je map is niet bijgewerkt: hij staat op \(name), niet op \(branch).")
        case .kept(.otherBranch(nil)):
            localized("Je map is niet bijgewerkt: hij staat niet op \(branch).")
        case .kept(.uncommitted(files: 1)):
            localized("Je map is niet bijgewerkt: er staat 1 bestand in dat niet gecommit is.")
        case .kept(.uncommitted(let files)):
            localized("Je map is niet bijgewerkt: er staan \(files) bestanden in die niet gecommit zijn.")
        case .kept(.ownCommits(1)):
            localized("Je map is niet bijgewerkt: je \(branch) heeft 1 eigen commit die niet op origin staat.")
        case .kept(.ownCommits(let commits)):
            localized("Je map is niet bijgewerkt: je \(branch) heeft \(commits) eigen commits die niet op origin staan.")
        case .kept(.failed(let message)):
            localized("Je map is niet bijgewerkt: \(message)")
        }
    }

    public var isKept: Bool {
        if case .kept = self { return true }
        return false
    }
}

/// Where *Project draaien* is for one repo, as the project chat shows it and tells it to Claude.
public enum ProjectRunState: Sendable, Equatable {
    case off
    /// Bringing the folder up to date.
    case updating
    /// The repo's setup script runs.
    case settingUp
    /// The setup script failed; nothing was started.
    case setupFailed
    /// Claude looks for the dev command.
    case searching
    /// Claude found this command in a folder that is not trusted: the user looks at it first.
    case confirm(String)
    /// The command runs, and nothing listens on the port yet.
    case starting(port: Int?)
    case running(port: Int?)
    /// The command ended by itself.
    case stopped
    case failed(String)

    /// Whether *Starten* makes sense now.
    public var canStart: Bool {
        switch self {
        case .off, .setupFailed, .stopped, .failed: true
        case .updating, .settingUp, .searching, .confirm, .starting, .running: false
        }
    }

    /// The address in the browser, once something listens there.
    public var address: URL? {
        guard case .running(let port?) = self else { return nil }
        return URL(string: "http://localhost:\(port)")
    }
}

/// The repo's own folder, ready for its dev server or with a setup script that failed.
public struct PreparedRun: Sendable, Equatable {
    public var checkout: Worktree
    public var update: CheckoutUpdate

    public var isReady: Bool { checkout.setupState != .failed }
}

/// *Project draaien* in the project chat: the newest default branch, in the repo's own folder (Besluiten, *Project
/// draaien*). Here everything up to the dev server; that one runs in a terminal tab, as in a worktree.
extension WorktreeService {
    public enum RunEvent: Sendable, Equatable {
        case updating
        case settingUp
        /// Output of the setup script.
        case line(String)
    }

    /// Brings the repo's own folder up to date with origin's default branch: a fast-forward, and only when nothing in
    /// it is uncommitted and the default branch is checked out. Throws only when the task was cancelled.
    public func updateCheckout(_ repo: Repo) async throws -> CheckoutUpdate {
        guard repo.remote != nil else { return .kept(.noRemote) }
        do {
            let branch = try await git.currentBranch(repo.url)
            guard branch == repo.defaultBranch else { return .kept(.otherBranch(branch)) }
            let ref = "origin/\(repo.defaultBranch)"
            try await git.fetch(repo.url, branch: repo.defaultBranch)
            let status = try await git.status(repo.url, compareRef: ref)
            guard status.behind > 0 else { return .current }
            guard status.isClean else { return .kept(.uncommitted(files: status.changedFiles)) }
            guard status.ahead == 0 else { return .kept(.ownCommits(status.ahead)) }
            try Task.checkCancellation()
            try await git.fastForward(to: ref, in: repo.url)
            return .updated(commits: status.behind)
        } catch {
            try Task.checkCancellation()
            return .kept(.failed(error.localizedDescription))
        }
    }

    /// Everything before the dev server: the update, a port, and the repo's setup script when it did not succeed yet for
    /// this commit. The caller starts the server when the result is ready.
    public func prepareRun(_ repo: Repo, onEvent: @escaping @Sendable (RunEvent) -> Void = { _ in }) async throws -> PreparedRun {
        onEvent(.updating)
        let update = try await updateCheckout(repo)
        var checkout = try await checkout(for: repo)
        // The setup script gets the port too. The dev server checks it again when it starts.
        let port = ports.portToStart(current: checkout.port, in: repo.portRange, taken: try database.takenPorts())
        if let port, port != checkout.port {
            checkout.port = port
            try database.update(checkout)
        }
        let stamp = await setupStamp(repo)
        guard needsSetup(checkout, repo: repo, stamp: stamp) else {
            // A script that failed before and was emptied since is no reason to stop.
            if checkout.setupState != .succeeded, checkout.setupState != .skipped {
                checkout.setupState = .skipped
                try database.update(checkout)
            }
            return PreparedRun(checkout: checkout, update: update)
        }
        // A script that starts after *Stop* would run to its end.
        try Task.checkCancellation()
        onEvent(.settingUp)
        checkout = try await runSetup(checkout, repo: repo) { onEvent(.line($0)) }
        checkout.setupStamp = checkout.setupState == .succeeded ? stamp : nil
        try database.update(checkout)
        try Task.checkCancellation()
        return PreparedRun(checkout: checkout, update: update)
    }

    /// A worktree gets its setup script once. The repo's own folder moves on with the default branch, so there it runs
    /// again for a new commit, a changed script, and after a failure.
    private func needsSetup(_ checkout: Worktree, repo: Repo, stamp: String?) -> Bool {
        guard !repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return stamp == nil || checkout.setupState != .succeeded || checkout.setupStamp != stamp
    }

    /// The commit and the script a setup belongs to; nil when git cannot tell the commit.
    private func setupStamp(_ repo: Repo) async -> String? {
        guard let head = try? await git.headCommit(repo.url).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let script = SHA256.hash(data: Data(repo.setupScript.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(head) \(script)"
    }
}
