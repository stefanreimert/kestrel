import Foundation
import Observation

/// The review of one worktree: its changes, which files are *Bekeken* and the comments not yet sent.
@MainActor @Observable
public final class ReviewStore {
    public let worktreeId: Int64
    public private(set) var changes: WorktreeChanges?
    /// Path → fingerprint of the diff that was marked *Bekeken*.
    public private(set) var reviewed: [String: String] = [:]
    /// Comments not yet sent to Claude, oldest first.
    public private(set) var comments: [ReviewComment] = []
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var loadedAt: Date?
    public var ignoreWhitespace = false {
        didSet { if ignoreWhitespace != oldValue { Task { await refresh() } } }
    }

    private let database: AppDatabase
    private let service: ReviewService
    @ObservationIgnored private var pending = false

    public init(worktreeId: Int64, database: AppDatabase, service: ReviewService) {
        self.worktreeId = worktreeId
        self.database = database
        self.service = service
        reloadStored()
    }

    /// Reads the diff again; a refresh asked for while one runs follows right after it.
    public func refresh() async {
        if isLoading {
            pending = true
            return
        }
        guard let worktree = try? database.worktree(id: worktreeId) else { return }
        isLoading = true
        defer { isLoading = false }
        repeat {
            pending = false
            do {
                changes = try await service.changes(
                    in: worktree.url, baseBranch: worktree.baseBranch, baseCommit: worktree.baseCommit,
                    ignoreWhitespace: ignoreWhitespace)
                error = nil
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
            loadedAt = Date()
            reloadStored()
        } while pending
    }

    private func reloadStored() {
        reviewed = (try? database.reviewedFiles(worktreeId: worktreeId)) ?? [:]
        comments = (try? database.openComments(worktreeId: worktreeId)) ?? []
    }

    public var files: [FileDiff] { changes?.files ?? [] }

    // MARK: Bekeken

    /// Marked *Bekeken* and not changed since; for a file of `files`. Cheap: the views ask it for every file each time
    /// they draw, so it takes the fingerprint worked out with the diff instead of hashing the file again.
    public func isReviewed(_ file: FileDiff) -> Bool {
        guard let mark = reviewed[file.path] else { return false }
        return mark == (changes?.fingerprints[file.path] ?? file.fingerprint)
    }

    public var reviewedCount: Int { files.filter(isReviewed).count }

    public func setReviewed(_ file: FileDiff, _ value: Bool) {
        try? database.setReviewed(worktreeId: worktreeId, path: file.path, fingerprint: value ? file.fingerprint : nil)
        reloadStored()
    }

    // MARK: Comments

    public func comments(for path: String) -> [ReviewComment] {
        comments.filter { $0.path == path }
    }

    /// The comments on one line of the diff.
    public func comments(for path: String, line: DiffLine) -> [ReviewComment] {
        guard let place = Self.place(of: line) else { return [] }
        return comments.filter { $0.path == path && $0.line == place.line && $0.side == place.side }
    }

    /// Where a comment on this diff line goes: new lines by their new number, removed lines by their old one.
    public static func place(of line: DiffLine) -> (line: Int, side: ReviewComment.Side)? {
        switch line.kind {
        case .added, .context: line.newLine.map { ($0, .new) }
        case .removed: line.oldLine.map { ($0, .old) }
        case .noNewline: nil
        }
    }

    @discardableResult
    public func addComment(path: String, line: DiffLine, text: String) -> ReviewComment? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let place = Self.place(of: line) else { return nil }
        let comment = try? database.insert(ReviewComment(
            worktreeId: worktreeId, path: path, line: place.line, side: place.side, lineText: line.text, text: body))
        reloadStored()
        return comment
    }

    public func updateComment(_ comment: ReviewComment, text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = comment.id else { return }
        if body.isEmpty {
            try? database.deleteComment(id: id)
        } else {
            var copy = comment
            copy.text = body
            try? database.update(copy)
        }
        reloadStored()
    }

    public func deleteComment(_ comment: ReviewComment) {
        guard let id = comment.id else { return }
        try? database.deleteComment(id: id)
        reloadStored()
    }

    /// Sends comments to a session as one message and marks them sent. False when the session cannot take it.
    @discardableResult
    public func send(_ selection: [ReviewComment]? = nil, to sessionId: Int64, sessions: SessionManager) -> Bool {
        let chosen = selection ?? comments
        guard !chosen.isEmpty, let session = sessions.session(sessionId), session.status != .done else { return false }
        sessions.send(ReviewComment.message(for: chosen), to: sessionId, delivery: .duringTurn)
        try? database.markSent(chosen.compactMap(\.id))
        reloadStored()
        return true
    }
}
