import Foundation
import GRDB

/// A remark on one line of the diff, kept until it is sent to Claude (Diff.html).
public struct ReviewComment: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum Side: String, Codable, Sendable {
        /// A line of the new file (added or context).
        case new
        /// A removed line, numbered in the old file.
        case old
    }

    public var id: Int64?
    public var worktreeId: Int64
    public var path: String
    public var line: Int
    public var side: Side
    /// The line as it was when the comment was made.
    public var lineText: String
    public var text: String
    public var createdAt: Date
    public var sentAt: Date?

    public static let databaseTableName = "reviewComment"

    public init(worktreeId: Int64, path: String, line: Int, side: Side, lineText: String, text: String, createdAt: Date = Date()) {
        self.worktreeId = worktreeId
        self.path = path
        self.line = line
        self.side = side
        self.lineText = lineText
        self.text = text
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// `Form.tsx:14` (old lines get a minus: `Form.tsx:-14`).
    public var location: String {
        "\((path as NSString).lastPathComponent):\(side == .old ? "-" : "")\(line)"
    }

    /// The message to Claude for one or more comments.
    public static func message(for comments: [ReviewComment]) -> String {
        let sorted = comments.sorted { ($0.path, $0.side == .old ? 0 : 1, $0.line) < ($1.path, $1.side == .old ? 0 : 1, $1.line) }
        var text = (comments.count == 1
            ? localized("Een opmerking bij de review van je wijzigingen:")
            : localized("Opmerkingen bij de review van je wijzigingen:")) + "\n"
        for comment in sorted {
            let place = comment.side == .old ? localized("regel \(comment.line) (verwijderd)") : localized("regel \(comment.line)")
            text += "\n- `\(comment.path)`, \(place)"
            let code = comment.lineText.trimmingCharacters(in: .whitespaces)
            if !code.isEmpty { text += ": `\(code.replacingOccurrences(of: "`", with: "'"))`" }
            text += "\n  " + comment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: "\n  ")
        }
        text += "\n\n" + localized("Verwerk ze in de code.")
        return text
    }
}

/// A file the user marked *Bekeken*, for this version of its diff.
public struct ReviewedFile: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var worktreeId: Int64
    public var path: String
    public var fingerprint: String

    public static let databaseTableName = "reviewedFile"

    public init(worktreeId: Int64, path: String, fingerprint: String) {
        self.worktreeId = worktreeId
        self.path = path
        self.fingerprint = fingerprint
    }
}

extension AppDatabase {
    /// Comments not yet sent to Claude, oldest first.
    public func openComments(worktreeId: Int64) throws -> [ReviewComment] {
        try writer.read { db in
            try ReviewComment
                .filter(Column("worktreeId") == worktreeId && Column("sentAt") == nil)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    @discardableResult
    public func insert(_ comment: ReviewComment) throws -> ReviewComment {
        var copy = comment
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ comment: ReviewComment) throws {
        try writer.write { db in try comment.update(db) }
    }

    public func deleteComment(id: Int64) throws {
        _ = try writer.write { db in try ReviewComment.deleteOne(db, key: id) }
    }

    public func markSent(_ ids: [Int64], at date: Date = Date()) throws {
        try writer.write { db in
            for id in ids {
                try db.execute(sql: "UPDATE reviewComment SET sentAt = ? WHERE id = ?", arguments: [date, id])
            }
        }
    }

    /// Path → fingerprint of the files marked *Bekeken*.
    public func reviewedFiles(worktreeId: Int64) throws -> [String: String] {
        let rows = try writer.read { db in
            try ReviewedFile.filter(Column("worktreeId") == worktreeId).fetchAll(db)
        }
        return Dictionary(rows.map { ($0.path, $0.fingerprint) }, uniquingKeysWith: { _, last in last })
    }

    public func setReviewed(worktreeId: Int64, path: String, fingerprint: String?) throws {
        try writer.write { db in
            if let fingerprint {
                try ReviewedFile(worktreeId: worktreeId, path: path, fingerprint: fingerprint).save(db)
            } else {
                _ = try ReviewedFile.deleteOne(db, key: ["worktreeId": worktreeId, "path": path])
            }
        }
    }
}
