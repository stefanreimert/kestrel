import Foundation

/// What ⌘K can do besides opening something (Zoeken.dc.html, *Acties*).
public enum SearchAction: Hashable, Sendable {
    case newProject
    /// *Ophalen van GitHub…*: open pull requests and branches on origin become worktrees (patch v0.10.1).
    case fetchFromGitHub
    case showToezicht
    case showInbox
    case showUsage
    case pauseAll
    /// *Nieuwe agent in kasboek*: an empty chat in that project.
    case newAgent(projectId: Int64)
}

/// One row of ⌘K.
public struct SearchResult: Identifiable, Hashable, Sendable {
    public enum Section: Int, CaseIterable, Sendable, Comparable {
        /// Agents, with their branch and pull request.
        case work
        /// Projects.
        case places
        case actions

        public var displayName: String {
            switch self {
            case .work: localized("Agents")
            case .places: localized("Projecten")
            case .actions: localized("Acties")
            }
        }

        public static func < (a: Section, b: Section) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Target: Hashable, Sendable {
        /// A node of the tree: `feature-100`.
        case node(String)
        case project(Int64)
        case action(SearchAction)
    }

    public var section: Section
    public var target: Target
    public var title: String
    /// "Busmaatschappij 1 · PR #57 · kestrel/vertraging".
    public var detail: String
    /// For agents: the state, for its colour.
    public var state: AgentState?
    public var score: Int

    public var id: String {
        switch target {
        case .node(let id): id
        case .project(let id): "project-\(id)"
        case .action(let action): "action-\(action)"
        }
    }
}

/// ⌘K (PLAN, fase 10 task 2): finds projects, agents, branches and pull requests, and offers actions. Every word
/// of the query must match; a match at the start of the title ranks highest, a match
/// only in the details (place, branch, PR) lowest; what waits for you or runs comes before what is done.
public struct SearchIndex: Sendable {
    /// At most this many rows per section.
    public static let perSection = 6

    private struct Entry {
        var result: SearchResult
        /// What the title is matched against, normalised.
        var title: String
        /// Branch, PR number, place and the like, normalised.
        var keys: String
        var active: Bool
    }

    private let workspace: Workspace
    private let entries: [Entry]
    /// *Nieuwe agent in …* per project; they show when the query matches them.
    private let projectActions: [SearchResult]

    public init(_ workspace: Workspace) {
        self.workspace = workspace
        var entries: [Entry] = []
        var projectActions: [SearchResult] = []
        let worktrees = Dictionary(workspace.snapshot.worktrees.compactMap { w in w.id.map { ($0, w) } },
                                   uniquingKeysWith: { a, _ in a })
        for project in workspace.projects {
            guard let projectId = project.project.id else { continue }
            entries.append(Entry(
                result: SearchResult(section: .places, target: .project(projectId), title: project.project.name,
                                     detail: Self.projectDetail(project, workspace: workspace), state: nil, score: 0),
                title: Self.normalize(project.project.name), keys: "", active: false))
            for node in project.nodes {
                let parent = node.parentWorktreeId.flatMap { workspace.node(worktreeId: $0)?.title }
                entries.append(Self.entry(node, place: project.project.name, parent: parent, worktrees: worktrees))
            }
            projectActions.append(SearchResult(
                section: .actions, target: .action(.newAgent(projectId: projectId)),
                title: localized("Nieuwe agent in \(project.project.name)"), detail: "⌘N", state: nil, score: 0))
        }
        self.entries = entries
        self.projectActions = projectActions
    }

    /// "1 repo · 5 agents · 2 wachten op jou · 1 klaar voor review".
    static func projectDetail(_ project: ProjectBranch, workspace: Workspace) -> String {
        let repos = project.repoIds.count, agents = project.nodes.count
        let ids = Set(project.nodes.map(\.id))
        let waiting = workspace.blocking.filter { ids.contains($0.nodeId) }.count
        let reviews = workspace.reviews.filter { ids.contains($0.nodeId) }.count
        var parts = [repos == 1 ? localized("1 repo") : localized("\(repos) repo’s"),
                     agents == 1 ? localized("1 agent") : localized("\(agents) agents")]
        if waiting > 0 { parts.append(waiting == 1 ? localized("1 wacht op jou") : localized("\(waiting) wachten op jou")) }
        if reviews > 0 { parts.append(localized("\(reviews) klaar voor review")) }
        return parts.joined(separator: " · ")
    }

    /// "kasboek · Sonnet · bezig · kestrel/valuta", or "in Valuta · wacht op jou · …" for a delegated agent.
    private static func entry(_ node: AgentNode, place: String, parent: String?, worktrees: [Int64: Worktree]) -> Entry {
        let worktree = node.worktreeId.flatMap { worktrees[$0] }
        var parts = [parent.map { localized("in \($0)") } ?? place]
        if let number = worktree?.prNumber {
            parts.append("PR #\(number)")
        } else {
            if let model = node.model { parts.append(model.shortName) }
            parts.append(node.state.displayName.lowercased())
        }
        if let branch = node.branch {
            parts.append(branch)
        }
        var keys = [place, node.branch ?? ""]
        if let number = worktree?.prNumber { keys += ["#\(number)", "pr \(number)", "pr#\(number)"] }
        let active: Bool = switch node.state {
        case .new, .running, .queued, .waiting, .review, .awaitingAgents, .failed: true
        case .idle, .handedIn, .prOpen, .merged, .done, .stopped: false
        }
        return Entry(
            result: SearchResult(section: .work, target: .node(node.id), title: node.title,
                                 detail: parts.joined(separator: " · "), state: node.state, score: 0),
            title: normalize(node.title), keys: normalize(keys.joined(separator: " ")), active: active)
    }

    // MARK: Searching

    /// The rows for `query`, by section and best first. An empty query gives what is going on now.
    public func search(_ query: String) -> [SearchResult] {
        let words = Self.normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return overview() }

        var scored: [(Entry, Int)] = []
        for entry in entries {
            guard let score = Self.score(entry, words: words) else { continue }
            scored.append((entry, score))
        }
        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.result.title.localizedStandardCompare(rhs.0.result.title) == .orderedAscending
        }

        let work = scored.filter { $0.0.result.section == .work }.prefix(Self.perSection).map { result($0) }
        let places = scored.filter { $0.0.result.section == .places }.prefix(Self.perSection).map { result($0) }
        var actions: [SearchResult] = []
        actions += projectActions.filter { Self.matches($0.title, words: words) }
        actions += generalActions().filter { Self.matches($0.title, words: words) }
        return work + places + Array(actions.prefix(Self.perSection))
    }

    /// No query: what waits for you or runs, then the general actions.
    private func overview() -> [SearchResult] {
        let waitingNodes = Set(workspace.waiting.map(\.nodeId))
        func waits(_ entry: Entry) -> Bool { waitingNodes.contains(entry.result.id) || entry.result.state == .waiting }
        let active = entries
            .filter { $0.result.section == .work && ($0.active || waits($0)) }
            .sorted { lhs, rhs in
                let l = waits(lhs), r = waits(rhs)
                if l != r { return l }
                return lhs.result.title.localizedStandardCompare(rhs.result.title) == .orderedAscending
            }
            .prefix(Self.perSection)
            .map(\.result)
        return active + generalActions()
    }

    private func generalActions() -> [SearchResult] {
        [
            action(.showInbox, localized("Voor jou"), detail: "⌘3"),
            action(.showToezicht, localized("Toezicht"), detail: "⌘1"),
            action(.showUsage, localized("Gebruik"), detail: "⌘2"),
            action(.newProject, localized("Nieuw project…")),
            action(.fetchFromGitHub, localized("Ophalen van GitHub…")),
            action(.pauseAll, localized("Alle agents pauzeren")),
        ]
    }

    private func action(_ action: SearchAction, _ title: String, detail: String = "") -> SearchResult {
        SearchResult(section: .actions, target: .action(action), title: title, detail: detail, state: nil, score: 0)
    }

    private func result(_ pair: (Entry, Int)) -> SearchResult {
        var result = pair.0.result
        result.score = pair.1
        return result
    }

    // MARK: Ranking

    /// The score of an entry, or nil when a word of the query matches nowhere.
    private static func score(_ entry: Entry, words: [String]) -> Int? {
        var total = 0
        for word in words {
            let inTitle = titleScore(entry.title, word: word)
            if inTitle > 0 {
                total += inTitle
            } else if entry.keys.contains(word) {
                total += 20
            } else {
                return nil
            }
        }
        if entry.active { total += 5 }
        if let state = entry.result.state {
            if state == .waiting { total += 8 }
            if [.done, .merged, .stopped].contains(state) { total -= 10 }
        }
        return total
    }

    /// 100 for the whole title, 80 for its start, 60 for the start of a word in it, 40 anywhere in it, 10 when the
    /// letters appear in order (a typo or abbreviation), else 0.
    static func titleScore(_ title: String, word: String) -> Int {
        if title == word { return 100 }
        if title.hasPrefix(word) { return 80 }
        let wordStarts = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(word) }
        if wordStarts { return 60 }
        if title.contains(word) { return 40 }
        if word.count >= 3, isSubsequence(word, of: title) { return 10 }
        return 0
    }

    private static func matches(_ title: String, words: [String]) -> Bool {
        let title = normalize(title)
        return words.allSatisfy { titleScore(title, word: $0) >= 40 }
    }

    /// The letters of `needle` in order, starting at the start of a word ("rtk" in "realtime koppeling"), so a few
    /// letters scattered over unrelated words do not count.
    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        guard let first = needle.first else { return true }
        var index = haystack.startIndex
        while let start = haystack[index...].firstIndex(of: first) {
            let atWordStart = start == haystack.startIndex || !haystack[haystack.index(before: start)].isLetter
            if atWordStart {
                var remaining = needle.dropFirst()
                for character in haystack[haystack.index(after: start)...] where character == remaining.first {
                    remaining = remaining.dropFirst()
                    if remaining.isEmpty { break }
                }
                if remaining.isEmpty { return true }
            }
            index = haystack.index(after: start)
        }
        return false
    }

    /// Lower case, without accents, with runs of spaces collapsed: "Café  Ritten" → "cafe ritten".
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
