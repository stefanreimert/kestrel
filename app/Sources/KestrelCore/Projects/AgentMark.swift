import Foundation

/// Something that stands out at an agent: how its branch stands against main, or what Toezicht saw. What Toezicht saw
/// is a small mark on the agent's row in the tree; the project chat gets them all.
public struct AgentMark: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        /// The branch conflicts with the base branch.
        case conflict
        /// The base branch moved on and changed files of this agent's work (information: updating is your choice).
        case baseMoved
        case stuck, contextFull, quiet
        /// It waits in the queue for the subscription limit (`QueueReason.isLimit`).
        case limit

        /// Whether the tree shows it. How a branch stands against main is only in *Signalen* on the agent's screen
        /// (Besluiten, *Conflicten alleen met main*).
        public var showsInTree: Bool {
            switch self {
            case .conflict, .baseMoved: false
            case .stuck, .contextFull, .quiet, .limit: true
            }
        }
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
    public static func marks(signals: [RepoSignals], supervision: [SignalRecord],
                             sessions: [Session]) -> [Int64: [AgentMark]] {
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
        }
        let worktreeOfSession = Dictionary(sessions.compactMap { s in s.id.map { ($0, s.worktreeId) } },
                                           uniquingKeysWith: { a, _ in a })
        for signal in supervision where signal.isOpen {
            let kind: AgentMark.Kind
            switch signal.kind {
            case .stuck: kind = .stuck
            case .contextFull: kind = .contextFull
            case .quiet: kind = .quiet
            case .overlap, .resumed: continue
            }
            let mark = AgentMark(kind: kind, tone: signal.tone == .warn ? .warn : .info, text: signal.title)
            if let id = target(of: signal, worktreeOfSession: worktreeOfSession) {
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
                && target(of: signal, worktreeOfSession: worktreeOfSession) == worktreeId
        }
    }

    /// The worktree a signal of Toezicht is about.
    static func target(of signal: SignalRecord, worktreeOfSession: [Int64: Int64]) -> Int64? {
        signal.worktreeId ?? signal.sessionId.flatMap { worktreeOfSession[$0] }
    }
}
