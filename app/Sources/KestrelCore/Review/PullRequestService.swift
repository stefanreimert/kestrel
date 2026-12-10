import Foundation

/// What goes into the commit and the pull request (PullRequest.html).
public struct PullRequestDraft: Equatable, Sendable {
    public var commitMessage: String
    public var title: String
    public var body: String
    /// The branch to merge into.
    public var base: String
    public var reviewers: [String]
    public var labels: [String]
    public var isDraft: Bool

    public init(
        commitMessage: String, title: String, body: String, base: String, reviewers: [String] = [], labels: [String] = [],
        isDraft: Bool = false
    ) {
        self.commitMessage = commitMessage
        self.title = title
        self.body = body
        self.base = base
        self.reviewers = reviewers
        self.labels = labels
        self.isDraft = isDraft
    }

    /// Splits "a, b c" into names.
    public static func names(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
    }
}

/// The steps of *Commit, push en PR maken*, in order.
public enum PullRequestStep: Int, CaseIterable, Sendable, Comparable {
    case commit, push, create

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum PullRequestStepState: Equatable, Sendable {
    case running
    case done(String)
    case skipped(String)
    case failed(String)
}

/// A pull request on GitHub as `gh pr view` reports it.
public struct PullRequestInfo: Equatable, Sendable, Decodable {
    public enum State: String, Sendable, Decodable {
        case open = "OPEN", closed = "CLOSED", merged = "MERGED"
    }

    public var number: Int
    public var url: String
    public var state: State
    public var isDraft: Bool?
    public var mergedAt: Date?
    public var title: String?
    /// The last commit of the PR's branch, as GitHub has it.
    public var headRefOid: String?

    public init(
        number: Int, url: String, state: State, isDraft: Bool? = nil, mergedAt: Date? = nil, title: String? = nil,
        headRefOid: String? = nil
    ) {
        self.number = number
        self.url = url
        self.state = state
        self.isDraft = isDraft
        self.mergedAt = mergedAt
        self.title = title
        self.headRefOid = headRefOid
    }
}

/// One CI check (`gh pr checks --json name,state,bucket,link,workflow`).
public struct CheckRun: Equatable, Sendable, Decodable, Identifiable {
    /// `pass`, `fail`, `pending`, `skipping` or `cancel`.
    public enum Bucket: String, Sendable, Decodable {
        case pass, fail, pending, skipping, cancel
    }

    public var name: String
    public var state: String
    public var bucket: Bucket
    public var link: String?
    public var workflow: String?

    public var id: String { (workflow ?? "") + "/" + name }

    public init(name: String, state: String, bucket: Bucket, link: String? = nil, workflow: String? = nil) {
        self.name = name
        self.state = state
        self.bucket = bucket
        self.link = link
        self.workflow = workflow
    }

    enum CodingKeys: String, CodingKey { case name, state, bucket, link, workflow }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        state = (try? c.decode(String.self, forKey: .state)) ?? ""
        let raw = (try? c.decode(String.self, forKey: .bucket)) ?? ""
        bucket = Bucket(rawValue: raw) ?? .pending
        link = try? c.decode(String.self, forKey: .link)
        workflow = try? c.decode(String.self, forKey: .workflow)
    }
}

/// All checks of a pull request in one word.
public enum ChecksSummary: Equatable, Sendable {
    case none
    case pending(done: Int, total: Int)
    case passed(Int)
    case failed([String])

    public init(_ checks: [CheckRun]) {
        let relevant = checks.filter { $0.bucket != .skipping }
        let failed = relevant.filter { $0.bucket == .fail || $0.bucket == .cancel }
        if relevant.isEmpty {
            self = .none
        } else if !failed.isEmpty {
            self = .failed(failed.map(\.name))
        } else if relevant.contains(where: { $0.bucket == .pending }) {
            self = .pending(done: relevant.filter { $0.bucket == .pass }.count, total: relevant.count)
        } else {
            self = .passed(relevant.count)
        }
    }

    public var text: String {
        switch self {
        case .none: localized("Geen controles")
        case .pending(let done, let total): localized("Controles bezig (\(done) van \(total))")
        case .passed(let count): count == 1 ? localized("Controle geslaagd") : localized("\(count) controles geslaagd")
        case .failed(let names): names.count == 1 ? localized("\(names[0]) mislukt") : localized("\(names.count) controles mislukt")
        }
    }

    /// The message to Claude about a red build.
    public static func failureMessage(_ checks: [CheckRun], pullRequest: Int) -> String {
        let failed = checks.filter { $0.bucket == .fail || $0.bucket == .cancel }
        var text = localized("De CI van pull request #\(pullRequest) is rood:") + "\n"
        for check in failed {
            text += "\n- \(check.workflow.map { "\($0) › " } ?? "")\(check.name)"
            if let link = check.link, !link.isEmpty { text += ": \(link)" }
        }
        text += "\n\n" + localized("Zoek de oorzaak (bijvoorbeeld met `gh run view --log-failed`), los het op en commit de oplossing.")
        return text
    }
}

/// Commit, push and `gh pr create`, CI status and merge state (SPEC, "Commit en PR", "CI-status").
public struct PullRequestService: Sendable {
    public let git: GitService
    public let gh: GhService

    public init(git: GitService, gh: GhService) {
        self.git = git
        self.gh = gh
    }

    /// Commits everything (`git add -A`), pushes the branch with `-u` and opens the pull request. A step that has
    /// nothing to do is skipped; a failing step stops the rest and throws.
    ///
    /// `existing`: the pull request the worktree already has (fetched from GitHub, or made earlier). While it is open
    /// the push updates it and `gh pr create` is not run: with another base it would open a second PR (NOTES,
    /// *Ophalen van GitHub*). A closed or merged one gets a new PR.
    public func create(
        _ draft: PullRequestDraft, in worktree: URL, branch: String, existing: Int? = nil,
        progress: @escaping @Sendable (PullRequestStep, PullRequestStepState) -> Void
    ) async throws -> PullRequestInfo {
        // 1. Commit
        progress(.commit, .running)
        let status = try await git.checked(["status", "--porcelain"], in: worktree)
        if status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            progress(.commit, .skipped(localized("Niets te committen")))
        } else {
            let message = draft.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else {
                progress(.commit, .failed(localized("Het commit-bericht is leeg.")))
                throw GhError(message: localized("Het commit-bericht is leeg."))
            }
            try await step(.commit, progress) {
                try await git.checked(["add", "-A"], in: worktree)
                // Hooks of the repo (pre-commit) may run tests: give them time.
                try await git.checked(["commit", "--quiet", "-m", message], in: worktree, timeout: .seconds(900))
            }
            let short = try await git.checked(["rev-parse", "--short", "HEAD"], in: worktree).trimmingCharacters(in: .whitespacesAndNewlines)
            progress(.commit, .done("Commit \(short)"))
        }

        // 2. Push
        progress(.push, .running)
        try await step(.push, progress) {
            try await git.checked(["push", "--quiet", "-u", "origin", branch], in: worktree, timeout: .seconds(300))
        }
        progress(.push, .done("origin/\(branch)"))

        // 3. Pull request
        progress(.create, .running)
        if let existing, let info = try? await view(existing, in: worktree), info.state == .open {
            progress(.create, .done(localized("#\(info.number) bijgewerkt")))
            return info
        }
        var args = ["pr", "create", "--base", draft.base, "--head", branch, "--title", draft.title, "--body", draft.body]
        if !draft.reviewers.isEmpty { args += ["--reviewer", draft.reviewers.joined(separator: ",")] }
        for label in draft.labels { args += ["--label", label] }
        if draft.isDraft { args.append("--draft") }
        let result = try await gh.run(args, in: worktree, timeout: .seconds(120))
        let output = result.stdout + "\n" + result.stderr
        guard let url = Self.pullRequestURL(in: output) else {
            let message = Self.firstLine(result.stderr) ?? localized("gh pr create is mislukt.")
            progress(.create, .failed(message))
            throw GhError(message: message)
        }
        let number = Self.number(from: url) ?? 0
        let existing = !result.succeeded
        progress(.create, .done(existing ? localized("Bestond al: #\(number)") : "#\(number)"))
        return PullRequestInfo(number: number, url: url, state: .open, isDraft: draft.isDraft, title: draft.title)
    }

    private func step(_ step: PullRequestStep, _ progress: @Sendable (PullRequestStep, PullRequestStepState) -> Void, _ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch {
            let message = (error as? GitError)?.message ?? error.localizedDescription
            progress(step, .failed(message.isEmpty ? localized("Mislukt") : message))
            throw error
        }
    }

    /// Merges a pull request on GitHub (`gh pr merge`), as a squash or a merge commit. The branch stays: cleaning up
    /// after the merge removes it with its worktree.
    public func merge(_ number: Int, method: MergeMethod, in folder: URL) async throws {
        let flag = method == .mergeCommit ? "--merge" : "--squash"
        let result = try await gh.run(["pr", "merge", String(number), flag], in: folder, timeout: .seconds(120))
        guard result.succeeded else {
            throw GhError(message: Self.firstLine(result.stderr) ?? Self.firstLine(result.stdout) ?? localized("gh pr merge is mislukt."))
        }
    }

    public func view(_ number: Int, in worktree: URL) async throws -> PullRequestInfo {
        let result = try await gh.run(["pr", "view", String(number), "--json", "number,url,state,isDraft,mergedAt,title,headRefOid"], in: worktree, timeout: .seconds(60))
        guard result.succeeded else { throw GhError(message: Self.firstLine(result.stderr) ?? localized("gh pr view is mislukt.")) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PullRequestInfo.self, from: Data(result.stdout.utf8))
    }

    /// The checks of a pull request; empty when it has none. `gh pr checks` exits with 8 while checks are pending
    /// and 1 when one failed, so the output counts, not the exit code.
    public func checks(_ number: Int, in worktree: URL) async throws -> [CheckRun] {
        let result = try await gh.run(["pr", "checks", String(number), "--json", "name,state,bucket,link,workflow"], in: worktree, timeout: .seconds(60))
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasPrefix("["), let checks = try? JSONDecoder().decode([CheckRun].self, from: Data(out.utf8)) {
            return checks
        }
        let all = (result.stdout + result.stderr).lowercased()
        if all.contains("no checks reported") { return [] }
        throw GhError(message: Self.firstLine(result.stderr) ?? localized("gh pr checks is mislukt."))
    }

    /// The GitHub login, for "gh ingelogd als …".
    public func login(in worktree: URL) async -> String? {
        guard let result = try? await gh.run(["api", "user", "--jq", ".login"], in: worktree, timeout: .seconds(30)), result.succeeded else { return nil }
        let login = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return login.isEmpty ? nil : login
    }

    static func pullRequestURL(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"https://[^\s]+/pull/\d+"#) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.last.flatMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    static func number(from url: String) -> Int? {
        url.split(separator: "/").last.flatMap { Int($0) }
    }

    static func firstLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
}

/// Claude proposes the commit message and the PR text in the session itself, so it knows what it did. The texts
/// come in the app's language (SPEC, Besluiten: "Taal en thema").
public enum PullRequestProposal {
    public static func prompt(base: String) -> String { prompt(base: base, language: Localization.language) }

    static func prompt(base: String, language: String) -> String {
        let markers = Markers(language: language)
        return Localization.string("""
            Stel een commit-bericht en een pull request voor de wijzigingen in deze worktree voor (naar \(base)). \
            Volg de stijl van eerdere commits in deze repo, maar schrijf in het Nederlands. Verander niets aan de \
            bestanden en antwoord alleen in dit formaat:
            """, language: language) + """


            \(markers.commit):
            \(Localization.string("<commit-bericht: korte eerste regel, eventueel een witregel en meer uitleg>", language: language))
            \(markers.title):
            \(Localization.string("<titel van de pull request>", language: language))
            \(markers.body):
            \(Localization.string("<beschrijving in Markdown: wat er verandert en hoe het getest is>", language: language))
            """
    }

    /// The section headings of the answer in one language.
    struct Markers {
        var commit = "COMMIT"
        var title: String
        var body: String

        init(language: String) {
            title = Localization.string("TITEL", language: language)
            body = Localization.string("BESCHRIJVING", language: language)
        }

        /// Heading (`TITEL:`) → section, for every language, so an answer to a prompt in the other language parses too.
        static var all: [String: Section] {
            var all: [String: Section] = [:]
            for markers in Localization.supported.map(Markers.init(language:)) {
                all[markers.commit + ":"] = .commit
                all[markers.title.uppercased() + ":"] = .title
                all[markers.body.uppercased() + ":"] = .body
            }
            return all
        }
    }

    enum Section { case commit, title, body }

    /// Commit message, title and body from Claude's answer; nil when the markers are missing.
    public static func parse(_ text: String) -> (commit: String, title: String, body: String)? {
        let markers = Markers.all
        var sections: [Section: [String]] = [:]
        var current: Section?
        for line in text.components(separatedBy: "\n") {
            let marker = line.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*#` "))
                .uppercased()
            if let section = markers[marker] {
                current = section
                sections[section] = []
            } else if let current {
                sections[current]?.append(line)
            }
        }
        func value(_ key: Section) -> String? {
            guard var lines = sections[key] else { return nil }
            // Drop a code fence around the section.
            while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty || first.hasPrefix("```") { lines.removeFirst() }
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty || last.hasPrefix("```") { lines.removeLast() }
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        guard let commit = value(.commit), let title = value(.title) else { return nil }
        return (commit, title.split(whereSeparator: \.isNewline).first.map(String.init) ?? title, value(.body) ?? "")
    }
}

extension GhService {
    /// Runs gh in `dir`, so it finds the repository from the checkout.
    func run(_ args: [String], in dir: URL, timeout: Duration) async throws -> CommandResult {
        try await runner.run(gh, args, cwd: dir, environment: Self.environment(), timeout: timeout)
    }
}
