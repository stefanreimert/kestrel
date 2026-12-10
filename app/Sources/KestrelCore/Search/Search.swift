import Foundation

/// What ⌘K can do besides opening something (Zoeken.dc.html, *Acties*).
public enum SearchAction: Hashable, Sendable {
    /// *Nieuw doel in Ritten…*: the *+ Nieuw* sheet in that area.
    case newGoal(areaId: Int64)
    /// *Ritten bijwerken vanaf main*: every feature worktree of the area merges its base branch.
    case updateArea(areaId: Int64)
    /// *Toezicht: wat kost Vertraging live tonen?*: the question goes to Toezicht's conversation.
    case askSupervisor(goalId: Int64)
    case newProject
    /// *Ophalen van GitHub…*: open pull requests and branches on origin become worktrees (patch v0.10.1).
    case fetchFromGitHub
    case showToezicht
    case showInbox
    case showUsage
    case pauseAll
}

/// One row of ⌘K.
public struct SearchResult: Identifiable, Hashable, Sendable {
    public enum Section: Int, CaseIterable, Sendable, Comparable {
        /// Goals and features (subtasks and own features), with their branch and pull request.
        case work
        /// Projects and areas.
        case places
        case actions

        public var displayName: String {
            switch self {
            case .work: localized("Doelen en features")
            case .places: localized("Onderdelen")
            case .actions: localized("Acties")
            }
        }

        public static func < (a: Section, b: Section) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Target: Hashable, Sendable {
        /// A node of the tree: `goal-7`, `task-71`, `feature-100`.
        case node(String)
        case area(Int64)
        case project(Int64)
        case action(SearchAction)
    }

    public var section: Section
    public var target: Target
    public var title: String
    /// "Busmaatschappij 1 › Ritten · 84% budget", "in Vertraging live tonen · PR #57".
    public var detail: String
    /// For goals and features: the state, for its colour.
    public var state: AgentState?
    public var isGoal: Bool
    public var score: Int

    public var id: String {
        switch target {
        case .node(let id): id
        case .area(let id): "area-\(id)"
        case .project(let id): "project-\(id)"
        case .action(let action): "action-\(action)"
        }
    }
}

/// ⌘K (PLAN, fase 10 task 2): finds projects, areas, goals, features, branches and pull requests, and offers actions
/// for the best match. Every word of the query must match; a match at the start of the title ranks highest, a match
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
        var areaId: Int64?
        var goalId: Int64?
        var active: Bool
    }

    private let workspace: Workspace
    private let entries: [Entry]

    /// - Parameter budgetPercent: per goal id, how much of its budget is spent (for "84% budget").
    public init(_ workspace: Workspace, budgetPercent: [Int64: Int] = [:]) {
        self.workspace = workspace
        var entries: [Entry] = []
        let worktrees = Dictionary(workspace.snapshot.worktrees.compactMap { w in w.id.map { ($0, w) } },
                                   uniquingKeysWith: { a, _ in a })
        for project in workspace.projects {
            guard let projectId = project.project.id else { continue }
            let areaCount = project.areas.filter { !$0.area.isCross }.count
            entries.append(Entry(
                result: SearchResult(section: .places, target: .project(projectId), title: project.project.name,
                                     detail: areaCount == 1 ? localized("Project · 1 onderdeel") : localized("Project · \(areaCount) onderdelen"),
                                     state: nil, isGoal: false, score: 0),
                title: Self.normalize(project.project.name), keys: "", areaId: nil, goalId: nil, active: false))
            for branch in project.areas {
                guard let areaId = branch.area.id else { continue }
                let paths = branch.paths.map(\.path)
                entries.append(Entry(
                    result: SearchResult(section: .places, target: .area(areaId), title: branch.area.displayName,
                                         detail: ([project.project.name] + paths.prefix(2)).joined(separator: " · "),
                                         state: nil, isGoal: false, score: 0),
                    title: Self.normalize(branch.area.displayName),
                    keys: Self.normalize(([project.project.name] + paths).joined(separator: " ")),
                    areaId: areaId, goalId: nil, active: false))
                for node in branch.nodes {
                    let place = [project.project.name, branch.area.displayName].joined(separator: " › ")
                    entries.append(Self.entry(node, place: place, parent: nil, worktrees: worktrees, budgetPercent: budgetPercent))
                    for child in node.children {
                        entries.append(Self.entry(child, place: place, parent: node, worktrees: worktrees, budgetPercent: budgetPercent))
                    }
                }
            }
        }
        self.entries = entries
    }

    private static func entry(_ node: AgentNode, place: String, parent: AgentNode?, worktrees: [Int64: Worktree],
                              budgetPercent: [Int64: Int]) -> Entry {
        let worktree = node.worktreeId.flatMap { worktrees[$0] }
        var parts: [String] = []
        if let parent {
            parts.append(localized("in \(parent.title)"))
        } else {
            parts.append(place)
        }
        if node.isGoal, let goalId = node.goalId, let percent = budgetPercent[goalId] {
            parts.append(localized("\(percent)% budget"))
        }
        if let number = worktree?.prNumber {
            parts.append("PR #\(number)")
        } else if !node.isGoal, let model = node.model {
            parts.append(model.shortName)
        }
        if parent == nil, !node.isGoal, let branch = node.branch {
            parts.append(branch)
        }
        var keys = [place, node.branch ?? ""]
        if let parent { keys.append(parent.title) }
        if let number = worktree?.prNumber { keys += ["#\(number)", "pr \(number)", "pr#\(number)"] }
        let active: Bool = switch node.state {
        case .running, .queued, .sleeping, .waiting, .review, .failed: true
        case .planned, .idle, .prOpen, .merged, .done, .stopped: false
        }
        return Entry(
            result: SearchResult(section: .work, target: .node(node.id), title: node.title,
                                 detail: parts.joined(separator: " · "), state: node.state, isGoal: node.isGoal, score: 0),
            title: normalize(node.title), keys: normalize(keys.joined(separator: " ")),
            areaId: node.areaId, goalId: node.goalId, active: active)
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
        var places = scored.filter { $0.0.result.section == .places }.map { result($0) }

        // The area of the best goal or feature belongs with it, as in the design ("vertraging" shows Ritten).
        let best = scored.first { $0.0.result.section == .work }?.0
        let bestArea = best?.areaId ?? scored.first { if case .area = $0.0.result.target { true } else { false } }?.0.areaId
        if let areaId = bestArea, !places.contains(where: { $0.target == .area(areaId) }),
           let area = entries.first(where: { $0.result.target == .area(areaId) }) {
            places.append(area.result)
        }
        places = Array(places.prefix(Self.perSection))

        var actions: [SearchResult] = []
        if let areaId = bestArea, let area = workspace.area(areaId)?.area {
            actions.append(action(.newGoal(areaId: areaId), localized("Nieuw doel in \(area.displayName)…"), detail: "⌘N"))
            if !(workspace.area(areaId)?.nodes.flatMap(\.flattened).filter({ $0.worktreeId != nil }).isEmpty ?? true) {
                actions.append(action(.updateArea(areaId: areaId), localized("\(area.displayName) bijwerken vanaf main")))
            }
        }
        // The best goal, or the goal of the best feature.
        let goal = scored.first { $0.0.result.isGoal }?.0
            ?? best?.goalId.flatMap { goalId in entries.first { $0.result.isGoal && $0.goalId == goalId } }
        if let goal, let goalId = goal.goalId {
            actions.append(action(.askSupervisor(goalId: goalId), localized("Toezicht: wat kost \(goal.result.title)?")))
        }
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
        SearchResult(section: .actions, target: .action(action), title: title, detail: detail, state: nil, isGoal: false, score: 0)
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
        if entry.result.isGoal { total += 2 }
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
