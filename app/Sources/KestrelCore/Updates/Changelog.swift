import Foundation

/// One `## [x.y.z] - Titel` section of `CHANGELOG.md`.
public struct ChangelogSection: Equatable, Sendable {
    /// Nil for `## [Unreleased]`.
    public var version: AppVersion?
    public var title: String?
    /// The bullet points, with wrapped lines joined.
    public var items: [String]

    public init(version: AppVersion?, title: String?, items: [String]) {
        self.version = version
        self.title = title
        self.items = items
    }

    public var isUnreleased: Bool { version == nil }

    /// "0.4.0 · Titel", or "Nog niet uitgebracht".
    public var heading: String {
        guard let version else { return localized("Nog niet uitgebracht") }
        if let title, !title.isEmpty { return "\(version) · \(title)" }
        return version.description
    }
}

/// Reads `CHANGELOG.md` in the Keep a Changelog style Kestrel uses.
public enum Changelog {
    public static func parse(_ text: String) -> [ChangelogSection] {
        var sections: [ChangelogSection] = []
        var current: ChangelogSection?
        var item: String?

        func flushItem() {
            if let text = item?.trimmingCharacters(in: .whitespaces), !text.isEmpty { current?.items.append(text) }
            item = nil
        }
        func flushSection() {
            flushItem()
            if let current { sections.append(current) }
            current = nil
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                flushSection()
                current = header(String(line.dropFirst(3)))
                continue
            }
            guard current != nil else { continue }
            if line.hasPrefix("#") {
                // A sub-heading (### Opgelost): ends the bullet, the heading itself is not a change.
                flushItem()
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushItem()
                item = String(line.dropFirst(2))
            } else if line.isEmpty {
                flushItem()
            } else if item != nil, raw.first?.isWhitespace == true {
                item! += " " + line
            } else {
                flushItem()
                item = line
            }
        }
        flushSection()
        return sections
    }

    /// The sections a user going from `installed` to `target` has not seen yet, newest first.
    /// `target` nil means "everything newer", and the Unreleased section is included when asked (channel Nieuwste).
    public static func changes(
        in sections: [ChangelogSection], after installed: AppVersion, upTo target: AppVersion?, includeUnreleased: Bool
    ) -> [ChangelogSection] {
        let picked = sections.filter { section in
            guard let version = section.version else { return includeUnreleased && !section.items.isEmpty }
            return version > installed && (target.map { version <= $0 } ?? true)
        }
        return picked.sorted { a, b in
            switch (a.version, b.version) {
            case (nil, _): true
            case (_, nil): false
            case let (x?, y?): x > y
            }
        }
    }

    /// `[0.3.0] - Titel`, `[Unreleased]`, `0.3.0`.
    static func header(_ text: String) -> ChangelogSection {
        var rest = text.trimmingCharacters(in: .whitespaces)
        var name = rest
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            name = String(rest[rest.index(after: rest.startIndex)..<close])
            rest = String(rest[rest.index(after: close)...])
        } else if let space = rest.firstIndex(of: " ") {
            name = String(rest[..<space])
            rest = String(rest[space...])
        } else {
            rest = ""
        }
        var title = rest.trimmingCharacters(in: .whitespaces)
        for separator in ["-", "–", "—"] where title.hasPrefix(separator) {
            title = String(title.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return ChangelogSection(version: AppVersion(name), title: title.isEmpty ? nil : title, items: [])
    }
}
