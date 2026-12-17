import Foundation

/// Something that stands out at an agent: a git conflict the checks found, or what Toezicht saw. The tree shows a
/// small mark on the agent's row and the agent's screen lists them, so you do not have to go to Toezicht or the
/// worktree screen to find out.
public struct AgentMark: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        /// The branch conflicts with the base branch or with another agent's work.
        case conflict
        /// The base branch moved on and changed files of this agent's work (information: updating is your choice).
        case baseMoved
        case stuck, overlap, contextFull, quiet
    }

    public var kind: Kind
    /// Orange needs you, blue is information.
    public var tone: SignalRecord.Tone
    /// One line: "Conflict met main in 2 bestanden".
    public var text: String

    public var id: String { "\(kind.rawValue)-\(text)" }

    public init(kind: Kind, tone: SignalRecord.Tone, text: String) {
        self.kind = kind
        self.tone = tone
        self.text = text
    }
}

public enum AgentMarks {
    /// The marks per worktree id: conflicts and a base branch that touches its work, from the checks (`signals`), and
    /// Toezicht's open signals (`supervision`). Orange ones first.
    public static func marks(signals: [RepoSignals], supervision: [SignalRecord], worktrees: [Worktree],
                             sessions: [Session]) -> [Int64: [AgentMark]] {
        let names = Dictionary(worktrees.compactMap { w in w.id.map { ($0, w.name.isEmpty ? w.branch : w.name) } },
                               uniquingKeysWith: { a, _ in a })
        var marks: [Int64: [AgentMark]] = [:]
        for repo in signals {
            for worktree in repo.worktrees where !worktree.baseConflicts.isEmpty {
                let count = worktree.baseConflicts.count
                let text = count == 1 ? localized("Conflict met \(repo.baseName) in 1 bestand")
                    : localized("Conflict met \(repo.baseName) in \(count) bestanden")
                marks[worktree.worktreeId, default: []].append(AgentMark(kind: .conflict, tone: .warn, text: text))
            }
            // Behind and touching its files, without a conflict: blue, for information (Besluiten, *Signalen bij de agent*).
            for worktree in repo.worktrees where worktree.baseConflicts.isEmpty && !worktree.baseTouches.isEmpty {
                let files = worktree.baseTouches
                let list = files.count > 2 ? files.prefix(2).joined(separator: ", ") + localized(" en nog \(files.count - 2)")
                    : files.joined(separator: ", ")
                marks[worktree.worktreeId, default: []].append(
                    AgentMark(kind: .baseMoved, tone: .info, text: localized("\(repo.baseName) raakt \(list)")))
            }
            for pair in repo.overlaps where !pair.conflicts.isEmpty {
                for id in [pair.first, pair.second] {
                    guard let other = pair.other(than: id), let name = names[other] else { continue }
                    let count = pair.conflicts.count
                    let text = count == 1 ? localized("Botst met \(name) in 1 bestand")
                        : localized("Botst met \(name) in \(count) bestanden")
                    marks[id, default: []].append(AgentMark(kind: .conflict, tone: .warn, text: text))
                }
            }
        }
        let worktreeOfSession = Dictionary(sessions.compactMap { s in s.id.map { ($0, s.worktreeId) } },
                                           uniquingKeysWith: { a, _ in a })
        for signal in supervision where signal.isOpen {
            let kind: AgentMark.Kind
            switch signal.kind {
            case .stuck: kind = .stuck
            case .overlap: kind = .overlap
            case .contextFull: kind = .contextFull
            case .quiet: kind = .quiet
            case .resumed: continue
            }
            let mark = AgentMark(kind: kind, tone: signal.tone == .warn ? .warn : .info, text: signal.title)
            for id in targets(of: signal, worktreeOfSession: worktreeOfSession) {
                marks[id, default: []].append(mark)
            }
        }
        return marks.mapValues { list in
            var seen = Set<String>()
            let unique = list.filter { seen.insert($0.id).inserted }
            return unique.filter { $0.tone == .warn } + unique.filter { $0.tone != .warn }
        }
    }

    /// Toezicht's open signals about a worktree, for the side column of its agent's screen.
    public static func signals(about worktreeId: Int64, in supervision: [SignalRecord], sessions: [Session]) -> [SignalRecord] {
        let worktreeOfSession = Dictionary(sessions.compactMap { s in s.id.map { ($0, s.worktreeId) } },
                                           uniquingKeysWith: { a, _ in a })
        return supervision.filter { signal in
            signal.isOpen && signal.kind != .resumed
                && targets(of: signal, worktreeOfSession: worktreeOfSession).contains(worktreeId)
        }
    }

    /// The worktrees a signal of Toezicht is about. *Botsing tussen hoofdagents* is about two: its subject names both.
    static func targets(of signal: SignalRecord, worktreeOfSession: [Int64: Int64]) -> [Int64] {
        if signal.kind == .overlap, signal.subject.hasPrefix("conflict:") {
            let ids = signal.subject.dropFirst("conflict:".count).split(separator: "-").compactMap { Int64($0) }
            if !ids.isEmpty { return ids }
        }
        if let id = signal.worktreeId { return [id] }
        if let session = signal.sessionId, let id = worktreeOfSession[session] { return [id] }
        return []
    }
}
