import Foundation

extension DiffLine {
    /// The number shown before it in the *Claude* tab, as in the CLI: the new one, or the old one for a line taken
    /// out.
    public var number: Int? { kind == .removed ? oldLine : newLine ?? oldLine }
}

extension DiffHunk {
    /// A hunk of the CLI's `structuredPatch`: lines `" kept"`, `"-gone"`, `"+new"`, numbered from the starts.
    init(oldStart: Int, newStart: Int, patch raw: [String]) {
        var old = oldStart, new = newStart
        let lines = raw.compactMap { line -> DiffLine? in
            guard let sign = line.first else { return nil }
            let text = String(line.dropFirst())
            switch sign {
            case "-":
                defer { old += 1 }
                return DiffLine(kind: .removed, text: text, oldLine: old, newLine: nil)
            case "+":
                defer { new += 1 }
                return DiffLine(kind: .added, text: text, oldLine: nil, newLine: new)
            case " ":
                defer { old += 1; new += 1 }
                return DiffLine(kind: .context, text: text, oldLine: old, newLine: new)
            default:
                // "\ No newline at end of file": the tab leaves it out.
                return nil
            }
        }
        self.init(oldStart: oldStart, oldCount: old - oldStart, newStart: newStart, newCount: new - newStart,
                  section: "", lines: lines)
    }

    /// Without numbers: what `old` held taken out and what `new` holds put in, for an edit without a patch.
    static func replacing(_ old: String?, with new: String?) -> DiffHunk {
        let removed = lines(of: old).map { DiffLine(kind: .removed, text: $0, oldLine: nil, newLine: nil) }
        let added = lines(of: new).map { DiffLine(kind: .added, text: $0, oldLine: nil, newLine: nil) }
        return DiffHunk(oldStart: 0, oldCount: removed.count, newStart: 0, newCount: added.count, section: "",
                        lines: removed + added)
    }

    static func lines(of text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

/// What the CLI tells about a step besides its result text (`tool_use_result` in stream-json, `toolUseResult` in a
/// transcript; NOTES, "Gegevens bij een toolresultaat"). Only what the *Claude* tab shows is kept: the whole file
/// that some tools send along stays out.
public struct ToolDetails: Sendable, Equatable {
    /// The change of an edit, or of a write over a file that was there.
    public var hunks: [DiffHunk]
    /// A write made a new file.
    public var createdFile: Bool
    /// The report of a helper that ended with `SubagentHandback` (`handbackReport.text`): the result text of its
    /// `Agent` call then only points to it (NOTES, "`SubagentHandback`").
    public var handbackReport: String?

    public init(hunks: [DiffHunk] = [], createdFile: Bool = false, handbackReport: String? = nil) {
        self.hunks = hunks
        self.createdFile = createdFile
        self.handbackReport = handbackReport
    }

    /// Nil when there is nothing in it Kestrel uses, or for the plain text an error comes with.
    public init?(_ json: JSONValue?) {
        guard let json, json.object != nil else { return nil }
        let patch = json["structuredPatch"]?.array ?? []
        hunks = patch.compactMap { hunk in
            guard let lines = hunk["lines"]?.array?.compactMap(\.string) else { return nil }
            return DiffHunk(oldStart: hunk["oldStart"]?.int ?? 1, newStart: hunk["newStart"]?.int ?? 1, patch: lines)
        }
        createdFile = json["type"]?.string == "create"
        handbackReport = json["handbackReport"]?["text"]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        if hunks.isEmpty, !createdFile, handbackReport == nil { return nil }
    }
}
