import Foundation

/// The kind of a change: the first word of a branch, a commit and a pull request title (Besluiten, *Namen van branch,
/// commit en PR*).
public enum ChangeKind: String, CaseIterable, Sendable, Identifiable {
    case feat, fix, refactor, perf, test, docs, build, ci, chore

    public var id: String { rawValue }

    /// What the kind is for, next to its name in the popup.
    public var summary: String {
        switch self {
        case .feat: localized("nieuwe functie")
        case .fix: localized("foutoplossing")
        case .refactor: localized("herstructurering")
        case .perf: localized("sneller")
        case .test: localized("tests")
        case .docs: localized("documentatie")
        case .build: localized("build en afhankelijkheden")
        case .ci: localized("CI")
        case .chore: localized("onderhoud")
        }
    }

    /// The kind a name or a first message points to, `feat` when nothing does. Only the first words count, so
    /// "… en draai de tests" at the end of a feature does not make it `test`.
    public static func guess(from text: String) -> ChangeKind { find(in: text) ?? .feat }

    /// The kind the text points to, if any.
    public static func find(in text: String) -> ChangeKind? {
        if let title = ChangeTitle.parse(text), let kind = title.kind { return kind }
        let first = ChangeName.words(text.replacing(/https?:\/\/\S+/, with: " ")).prefix(10)
        let words = withoutErrorMessages(Array(first))
        for (kind, stems) in keywords where words.contains(where: { word in stems.contains { word.hasPrefix($0) } }) {
            return kind
        }
        return nil
    }

    /// `words` without those for what an app shows or does about errors: "Foutmeldingen onder het veld" and "Add error
    /// handling" ask for a feature. When you get or see such a message ("Ik krijg een foutmelding"), it does point to a
    /// fault, so then the words stay.
    private static func withoutErrorMessages(_ words: [String]) -> [String] {
        guard !words.contains(where: seesError.contains) else { return words }
        return words.joined(separator: " ")
            .replacing(/\b(?:fout|error) ?(?:melding|bericht|tekst|pagina|afhandeling|message|text|page|handling)\w*/, with: "")
            .split(separator: " ").map(String.init)
    }

    /// Words of someone who runs into an error. Not "krijgt": "de gebruiker krijgt een foutmelding" describes a feature.
    private static let seesError: Set<String> = [
        "krijg", "kreeg", "geeft", "gaf", "get", "getting", "got", "gives", "gave", "throws",
    ]

    /// Word stems per kind, Dutch and English, in the order they are tried.
    private static let keywords: [(ChangeKind, [String])] = [
        (.fix, ["fix", "bug", "repareer", "repareren", "herstel", "crash", "fout", "kapot", "broken", "error", "faal",
                "fail", "mislukt", "regressie", "regression"]),
        (.docs, ["docs", "documentatie", "documenteer", "readme", "changelog", "documentation", "document"]),
        (.test, ["test", "unittest"]),
        (.perf, ["perf", "sneller", "versnel", "optimaliseer", "optimize", "optimise", "traag", "slow", "faster",
                 "speed"]),
        (.refactor, ["refactor", "herschrijf", "herstructureer", "omzetten", "verplaats", "hernoem", "rename",
                     "restructure", "rewrite", "opschonen", "cleanup", "opsplitsen", "extract"]),
        (.ci, ["ci", "workflow", "pipeline"]),
        (.build, ["build", "dependency", "dependencies", "afhankelijkhe", "bump", "upgrade"]),
        (.chore, ["chore", "onderhoud"]),
    ]
}

/// The issue a change belongs to: `#48` on GitHub, or a key such as `WEB-48` from Jira, Linear and the like.
public struct IssueRef: Sendable, Hashable {
    /// `#48` or `WEB-48`.
    public let text: String

    /// What you type in the field: `#48`, `48`, `WEB-48`, `web-48` or a link to the issue. Nil for anything else, so
    /// "geen" or "-" from Claude leaves the issue empty.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = Self.inLink(trimmed) {
            self = found
        } else if let match = trimmed.wholeMatch(of: /#?(\d{1,7})/) {
            text = "#" + match.1
        } else if trimmed.wholeMatch(of: /[A-Za-z][A-Za-z0-9]{1,9}-\d{1,7}/) != nil,
                  !Self.notIssues.contains(trimmed.uppercased().split(separator: "-")[0].description) {
            text = trimmed.uppercased()
        } else {
            return nil
        }
    }

    private init(text: String) { self.text = text }

    public var isGitHub: Bool { text.hasPrefix("#") }

    /// In a branch name: `48` or `WEB-48`.
    public var branchPart: String { isGitHub ? String(text.dropFirst()) : text }

    /// The last line of the pull request's description: GitHub closes its issue with the merge.
    public var bodyLine: String { isGitHub ? "Closes \(text)" : "Issue: \(text)" }

    /// The first issue in a name or a message: a link to an issue, `#48`, or a key in capitals such as `WEB-48`. Not in
    /// a code block: a pasted stack says "closure #1 in …".
    public static func find(in message: String) -> IssueRef? {
        let text = message.replacing(/```[\s\S]*?(?:```|\z)/, with: " ")
        if let found = inLink(text) { return found }
        if let match = text.firstMatch(of: /(?:^|[\s(\[])#(\d{1,7})\b/) { return IssueRef(text: "#" + match.1) }
        for match in text.matches(of: /\b([A-Z][A-Z0-9]{1,9})-(\d{1,7})\b/) where !notIssues.contains(String(match.1)) {
            return IssueRef(text: "\(match.1)-\(match.2)")
        }
        return nil
    }

    /// An issue in a link: GitHub and GitLab (`/issues/48`), Jira (`/browse/WEB-48`), Linear (`/issue/WEB-48`).
    private static func inLink(_ text: String) -> IssueRef? {
        if let match = text.firstMatch(of: /https?:\/\/\S+?\/issues\/(\d+)/) { return IssueRef(text: "#" + match.1) }
        if let match = text.firstMatch(of: /https?:\/\/\S+?\/(?:browse|issue)\/([A-Za-z][A-Za-z0-9]{1,9}-\d+)/) {
            return IssueRef(text: match.1.uppercased())
        }
        return nil
    }

    /// Names with a number that are no issue keys.
    private static let notIssues: Set<String> = [
        "UTF", "ISO", "SHA", "MD", "RFC", "HTTP", "TLS", "SSL", "IPV", "ES", "CVE", "COVID", "GPT", "WCAG", "UTC", "GMT",
        "PEP", "IEEE", "ECMA", "SQL", "X",
    ]
}

/// A title in the form `<soort>(<issue>): <titel>`, or `<soort>: <titel>` without an issue.
public struct ChangeTitle: Sendable, Equatable {
    public var kind: ChangeKind?
    public var issue: IssueRef?
    public var subject: String

    public init(kind: ChangeKind?, issue: IssueRef?, subject: String) {
        self.kind = kind
        self.issue = issue
        self.subject = subject
    }

    public var text: String { Self.compose(kind: kind ?? .feat, issue: issue, subject: subject) }

    public static func compose(kind: ChangeKind, issue: IssueRef?, subject: String) -> String {
        let subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return kind.rawValue + (issue.map { "(\($0.text))" } ?? "") + ": " + subject
    }

    /// The parts of a line that starts with a known kind (`fix(#48): …`, `refactor: …`); nil otherwise. Kinds outside
    /// the list (`style`, `revert`) count as a prefix too, without a kind.
    public static func parse(_ line: String) -> ChangeTitle? {
        let first = line.split(whereSeparator: \.isNewline).first.map(String.init) ?? line
        guard let match = first.firstMatch(of: /^\s*([A-Za-z]+)(?:\(([^)]*)\))?!?:\s*(.*)$/) else { return nil }
        let word = match.1.lowercased()
        let kind = ChangeKind(rawValue: word) ?? (word == "feature" ? .feat : nil)
        guard kind != nil || ["style", "revert"].contains(word) else { return nil }
        return ChangeTitle(kind: kind, issue: match.2.flatMap { IssueRef(String($0)) }, subject: String(match.3))
    }

    /// `message` with `kind` and `issue` at the start of its first line, in place of a prefix it had.
    public static func retag(_ message: String, kind: ChangeKind, issue: IssueRef?) -> String {
        var lines = message.components(separatedBy: "\n")
        guard let first = lines.first else { return message }
        let subject = parse(first)?.subject ?? first
        lines[0] = compose(kind: kind, issue: issue, subject: subject)
        return lines.joined(separator: "\n")
    }
}

enum ChangeName {
    /// Lower-case words without accents.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "nl_NL"))
            .lowercased()
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
            .map(String.init)
    }
}

extension BranchName {
    /// The branch of a new agent: `<soort>/<issue>-<naam>`, e.g. `feat/WEB-48-routing-omzetten` (Besluiten, *Namen van
    /// branch, commit en PR*). The name comes from `text` (its name, else its first message); kind and issue from
    /// `text`, else from `message`.
    public static func conventional(from text: String, message: String = "") -> String {
        let kind = ChangeKind.find(in: text) ?? ChangeKind.guess(from: message)
        let issue = IssueRef.find(in: text) ?? IssueRef.find(in: message)
        var rest = ChangeTitle.parse(text)?.subject ?? text
        rest = rest.replacing(/https?:\/\/\S+/, with: " ")
        if let issue { rest = rest.replacing(issue.text, with: " ") }
        var words = ChangeName.words(rest)
        if let first = words.first, ChangeKind(rawValue: first) != nil { words.removeFirst() }
        let name = suggest(from: words.joined(separator: " "), prefix: "")
        return compose(kind: kind, issue: issue, name: name.isEmpty ? "agent" : name)
    }

    static func compose(kind: ChangeKind, issue: IssueRef?, name: String) -> String {
        kind.rawValue + "/" + (issue.map { $0.branchPart + "-" } ?? "") + name
    }

    /// The branch with another kind and issue, for *Commit en PR…*. Only for a branch in Kestrel's form
    /// (`<soort>/…`, or `kestrel/…` from before `v0.24.0`); a name you chose yourself stays (nil).
    public static func retag(_ branch: String, kind: ChangeKind, issue: IssueRef?) -> String? {
        guard let slash = branch.firstIndex(of: "/") else { return nil }
        let prefix = String(branch[..<slash])
        guard ChangeKind(rawValue: prefix) != nil || prefix == "kestrel" else { return nil }
        var name = String(branch[branch.index(after: slash)...])
        // An issue the branch already had goes; the new one comes in its place.
        if let match = name.firstMatch(of: /^[A-Z][A-Z0-9]{1,9}-\d+-/) {
            name.removeSubrange(match.range)
        } else if let issue, issue.isGitHub, name.hasPrefix(issue.branchPart + "-") {
            name.removeFirst(issue.branchPart.count + 1)
        }
        return compose(kind: kind, issue: issue, name: name.isEmpty ? "agent" : name)
    }

    /// The issue in a branch of Kestrel's form, when it is a key (`fix/WEB-48-…`). A number stays out: in
    /// `feat/2-factor` it is no issue.
    public static func issue(in branch: String) -> IssueRef? {
        guard let match = branch.firstMatch(of: /^[a-z]+\/([A-Z][A-Z0-9]{1,9}-\d+)-/) else { return nil }
        return IssueRef(String(match.1))
    }
}
