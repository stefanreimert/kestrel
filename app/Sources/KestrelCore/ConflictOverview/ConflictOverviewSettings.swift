import Foundation
import GRDB

/// The conflict overview options of one repo (SPEC, "Conflictoverzicht"; PLAN, besluiten G and I).
public struct ConflictOverviewSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var repoId: Int64
    /// Merge the base branch into worktrees by itself when that goes without a conflict. Off by default.
    public var autoUpdate: Bool = false
    /// The numbering agreement every session of the repo gets. Nil: the standard text in the app's language;
    /// empty: none.
    public var numberingRule: String?

    public static let databaseTableName = "seinhuisSettings"

    public init(repoId: Int64, autoUpdate: Bool = false, numberingRule: String? = nil) {
        self.repoId = repoId
        self.autoUpdate = autoUpdate
        self.numberingRule = numberingRule
    }

    /// The standard agreement (besluit G), in the app's language.
    public static var standardNumberingRule: String {
        localized("Nieuwe bugs worden een GitHub-issue (`gh issue create`). Geef nieuwe punten in plannen geen nummer; dat gebeurt op main na de merge.")
    }

    /// The agreement that applies: the standard one when none was set, nothing when it was emptied.
    public var effectiveNumberingRule: String? {
        let text = (numberingRule ?? Self.standardNumberingRule).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// What a session gets with `--append-system-prompt` (NOTES, "Systeemprompt aanvullen").
    public var systemPrompt: String? {
        effectiveNumberingRule.map { localized("Afspraak over nummers in deze repo (van Kestrel):") + "\n" + $0 }
    }
}

/// A list of numbered items in a repo, such as bugs in `docs/BUGS.md` (`B-(\d+)`) or one file per item in
/// `docs/bugs/` (`^(\d+)-`). The conflict overview reports a number that two branches use for different things.
public struct NumberSeries: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var repoId: Int64
    public var name: String
    /// A file, or a folder ending in `/` whose file names carry the numbers.
    public var path: String
    /// A regular expression; its first group is the number, else the whole match.
    public var pattern: String

    public static let databaseTableName = "numberSeries"

    public init(id: Int64? = nil, repoId: Int64, name: String, path: String, pattern: String) {
        self.id = id
        self.repoId = repoId
        self.name = name
        self.path = path
        self.pattern = pattern
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isFolder: Bool { path.hasSuffix("/") }

    /// Whether the pattern is a valid regular expression.
    public var isValidPattern: Bool { (try? NSRegularExpression(pattern: pattern)) != nil }
}

/// The numbered items found in one version of a series: number → title (the first line or file name with it).
public struct NumberedItems: Sendable, Equatable {
    public var titles: [String: String]
    /// Number → the text the pattern matched, such as `B-14` for the number `14`.
    public var labels: [String: String] = [:]

    public init(titles: [String: String] = [:], labels: [String: String] = [:]) {
        self.titles = titles
        self.labels = labels
    }

    /// Items in the lines of a file: the first line with a number defines it, later mentions are references.
    public static func parse(lines text: String, pattern: NSRegularExpression) -> NumberedItems {
        var items = NumberedItems()
        for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            guard let found = match(String(line), pattern), items.titles[found.number] == nil else { continue }
            items.titles[found.number] = found.title
            items.labels[found.number] = found.label
        }
        return items
    }

    /// Items in file names, one per file; the title is the name without the number and the extension.
    public static func parse(fileNames: [String], pattern: NSRegularExpression) -> NumberedItems {
        var items = NumberedItems()
        for name in fileNames.sorted() {
            let stem = (name as NSString).deletingPathExtension
            guard let found = match(stem, pattern), items.titles[found.number] == nil else { continue }
            items.titles[found.number] = found.title
            items.labels[found.number] = found.label
        }
        return items
    }

    private static func match(_ text: String, _ pattern: NSRegularExpression) -> (number: String, title: String, label: String)? {
        let range = NSRange(text.startIndex..., in: text)
        guard let result = pattern.firstMatch(in: text, range: range) else { return nil }
        let numberRange = result.numberOfRanges > 1 && result.range(at: 1).location != NSNotFound ? result.range(at: 1) : result.range
        guard let swiftNumber = Range(numberRange, in: text), let whole = Range(result.range, in: text) else { return nil }
        let number = String(text[swiftNumber])
        guard !number.isEmpty else { return nil }
        var rest = text
        rest.removeSubrange(whole)
        let label = String(text[whole]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters).union(.symbols))
        return (number, rest.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)),
                label.isEmpty ? number : label)
    }

    /// Titles that only differ in case, spacing or punctuation are the same item.
    public static func sameTitle(_ a: String, _ b: String) -> Bool {
        normalized(a) == normalized(b)
    }

    static func normalized(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
