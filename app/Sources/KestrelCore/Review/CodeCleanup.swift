import Foundation
import Observation

/// *Code opruimen* (spec, Besluiten, *Code opruimen vóór de PR*): three messages to a main agent, each after the
/// `result` of the one before: `/simplify`, then `/code-review`, then a plain message to fix what it found. Over his
/// whole branch, so also over the merged work of his agents. Kept in memory; the Review shows the outcome with the
/// checks.
@MainActor @Observable
public final class CodeCleanup {
    public enum Step: String, CaseIterable, Sendable, Identifiable {
        case simplify, review, fix

        public var id: String { rawValue }

        /// The name in the list of checks.
        public var title: String {
            switch self {
            case .simplify: "/simplify"
            case .review: "/code-review"
            case .fix: localized("Bevindingen oplossen")
            }
        }
    }

    public enum State: Equatable, Sendable {
        case running
        /// The answer of the turn (the `result` text).
        case done(String)
        case failed(String)

        /// The first line of the answer: short enough for a row.
        public var summary: String? {
            guard case .done(let text) = self else { return nil }
            return text.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
        }
    }

    public let sessionId: Int64
    public private(set) var states: [Step: State] = [:]
    public private(set) var startedAt: Date?
    public private(set) var finishedAt: Date?

    public init(sessionId: Int64) {
        self.sessionId = sessionId
    }

    public var isRunning: Bool { startedAt != nil && finishedAt == nil }

    /// Whether every step ended with an answer.
    public var succeeded: Bool { Step.allCases.allSatisfy { if case .done = states[$0] { true } else { false } } }

    /// The messages, with the base branch when it is not the repo's default (the skills compare with `origin/HEAD`
    /// by themselves). Only `/simplify` gets it as argument: the argument of `/code-review` is what to review, not
    /// what to compare with; the follow-up names it instead.
    public static func messages(base: String?) -> [Step: String] {
        let simplify = base.map { localized("/simplify Vergelijk met \($0): git diff \($0)...HEAD.") } ?? "/simplify"
        let compare = base.map { localized(" Mijn branch begint bij \($0), dus wat al in \($0) zat, hoort er niet bij.") } ?? ""
        return [
            .simplify: simplify,
            .review: "/code-review",
            .fix: localized("Los de bevindingen van /code-review op die kloppen en draai de tests.\(compare) Zijn er geen bevindingen, zeg dat dan in één zin."),
        ]
    }

    /// The base to name: nil when the worktree starts from the repo's default branch.
    public static func base(of worktree: Worktree, defaultBranch: String) -> String? {
        let ref = worktree.baseBranch.hasPrefix("origin/") ? String(worktree.baseBranch.dropFirst("origin/".count)) : worktree.baseBranch
        return ref.isEmpty || ref == defaultBranch ? nil : ref
    }

    /// Runs the three steps and stops at the first that gets no answer (the session is busy or archived, the turn
    /// fails or takes longer than `timeout`). True when all three answered.
    @discardableResult
    public func run(sessions: SessionManager, base: String?, timeout: Duration = .seconds(3600)) async -> Bool {
        guard !isRunning else { return false }
        states = [:]
        startedAt = Date()
        finishedAt = nil
        defer { finishedAt = Date() }
        let messages = Self.messages(base: base)
        for step in Step.allCases {
            states[step] = .running
            guard let answer = await sessions.ask(messages[step]!, sessionId: sessionId, timeout: timeout) else {
                states[step] = .failed(sessions.runtime(sessionId)?.isWorking == true
                    ? localized("Claude was nog bezig of het duurde te lang.")
                    : localized("Claude gaf geen antwoord."))
                return false
            }
            states[step] = .done(answer)
        }
        return true
    }
}
