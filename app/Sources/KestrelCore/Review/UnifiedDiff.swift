import CryptoKit
import Foundation

/// One line of a hunk.
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case context, added, removed
        /// `\ No newline at end of file`, belonging to the line before it.
        case noNewline
    }

    public var kind: Kind
    public var text: String
    /// Line number in the old file (context and removed lines).
    public var oldLine: Int?
    /// Line number in the new file (context and added lines).
    public var newLine: Int?

    public init(kind: Kind, text: String, oldLine: Int?, newLine: Int?) {
        self.kind = kind
        self.text = text
        self.oldLine = oldLine
        self.newLine = newLine
    }
}

/// `@@ -a,b +c,d @@ section` and its lines.
public struct DiffHunk: Equatable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    /// The text after the second `@@`, often the enclosing function.
    public var section: String
    public var lines: [DiffLine]

    public var header: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" + (section.isEmpty ? "" : " " + section)
    }
}

/// The changes to one file.
public struct FileDiff: Equatable, Sendable, Identifiable {
    public enum Change: String, Sendable, Equatable {
        case added, modified, deleted, renamed, copied

        /// A, M, D, R, C as git shows them.
        public var letter: String {
            switch self {
            case .added: "A"
            case .modified: "M"
            case .deleted: "D"
            case .renamed: "R"
            case .copied: "C"
            }
        }
    }

    public var oldPath: String?
    public var newPath: String?
    public var change: Change
    public var isBinary: Bool
    /// Untracked and not yet known to git.
    public var isUntracked: Bool
    /// Too large to show; only counted.
    public var isTooLarge: Bool
    public var hunks: [DiffHunk]
    /// Mode change such as `100644 → 100755`.
    public var modeChange: String?

    public init(
        oldPath: String?, newPath: String?, change: Change, isBinary: Bool = false, isUntracked: Bool = false,
        isTooLarge: Bool = false, hunks: [DiffHunk] = [], modeChange: String? = nil
    ) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.change = change
        self.isBinary = isBinary
        self.isUntracked = isUntracked
        self.isTooLarge = isTooLarge
        self.hunks = hunks
        self.modeChange = modeChange
    }

    /// The path in the working tree (the old path for a deleted file).
    public var path: String { newPath ?? oldPath ?? "" }
    public var id: String { path }
    public var fileName: String { (path as NSString).lastPathComponent }

    public var additions: Int { count(.added) }
    public var deletions: Int { count(.removed) }

    private func count(_ kind: DiffLine.Kind) -> Int {
        hunks.reduce(0) { total, hunk in hunk.lines.reduce(total) { $1.kind == kind ? $0 + 1 : $0 } }
    }

    /// Changes when the diff of this file changes; *Bekeken* holds until then. It hashes the whole diff of the file,
    /// so ask `WorktreeChanges.fingerprints` where you can. Stored in the database: the bytes hashed must stay as
    /// they are, or every file marked *Bekeken* loses its mark.
    public var fingerprint: String {
        var hasher = SHA256()
        // The lines in one buffer: a hash update per line is slow on a diff of many thousands of lines.
        var buffer: [UInt8] = []
        buffer.reserveCapacity(1 << 16)
        func add(_ text: String) {
            buffer.append(contentsOf: text.utf8)
            if buffer.count >= 1 << 16 {
                buffer.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                buffer.removeAll(keepingCapacity: true)
            }
        }
        add("\(change.rawValue)|\(oldPath ?? "")|\(newPath ?? "")|\(isBinary)|\(modeChange ?? "")\n")
        for hunk in hunks {
            add(hunk.header)
            for line in hunk.lines {
                add(line.kind.name)
                add(line.text)
                add("\n")
            }
        }
        buffer.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension DiffLine.Kind {
    /// As `"\(kind)"` writes it, without the reflection that costs: part of `FileDiff.fingerprint`.
    fileprivate var name: String {
        switch self {
        case .context: "context"
        case .added: "added"
        case .removed: "removed"
        case .noNewline: "noNewline"
        }
    }
}

/// Parses `git diff` output (unified format, `a/` and `b/` prefixes). Unknown lines are skipped.
public enum UnifiedDiff {
    public static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = []
        var file: FileDiff?
        var hunk: DiffHunk?
        var oldLine = 0
        var newLine = 0

        func flushHunk() {
            if let h = hunk { file?.hunks.append(h) }
            hunk = nil
        }
        func flushFile() {
            flushHunk()
            if let f = file { files.append(f) }
            file = nil
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("diff --git ") {
                flushFile()
                let (old, new) = gitHeaderPaths(String(line.dropFirst("diff --git ".count)))
                file = FileDiff(oldPath: old, newPath: new, change: .modified)
                continue
            }
            guard file != nil else { continue }

            if hunk != nil {
                if line.hasPrefix("@@") {
                    flushHunk()
                } else if line.hasPrefix("+") {
                    hunk?.lines.append(DiffLine(kind: .added, text: String(line.dropFirst()), oldLine: nil, newLine: newLine))
                    newLine += 1
                    continue
                } else if line.hasPrefix("-") {
                    hunk?.lines.append(DiffLine(kind: .removed, text: String(line.dropFirst()), oldLine: oldLine, newLine: nil))
                    oldLine += 1
                    continue
                } else if line.hasPrefix(" ") || line.isEmpty {
                    if line.isEmpty, isHunkComplete(hunk!) { continue }
                    hunk?.lines.append(DiffLine(kind: .context, text: String(line.dropFirst()), oldLine: oldLine, newLine: newLine))
                    oldLine += 1
                    newLine += 1
                    continue
                } else if line.hasPrefix("\\") {
                    hunk?.lines.append(DiffLine(kind: .noNewline, text: String(line.dropFirst(2)), oldLine: nil, newLine: nil))
                    continue
                } else {
                    flushHunk()
                }
            }

            if line.hasPrefix("@@"), let parsed = hunkHeader(line) {
                hunk = parsed
                oldLine = parsed.oldStart
                newLine = parsed.newStart
            } else if line.hasPrefix("new file mode") {
                file?.change = .added
                file?.oldPath = nil
            } else if line.hasPrefix("deleted file mode") {
                file?.change = .deleted
                file?.newPath = nil
            } else if line.hasPrefix("rename from ") {
                file?.change = .renamed
                file?.oldPath = unquote(String(line.dropFirst("rename from ".count)))
            } else if line.hasPrefix("rename to ") {
                file?.change = .renamed
                file?.newPath = unquote(String(line.dropFirst("rename to ".count)))
            } else if line.hasPrefix("copy from ") {
                file?.change = .copied
                file?.oldPath = unquote(String(line.dropFirst("copy from ".count)))
            } else if line.hasPrefix("copy to ") {
                file?.change = .copied
                file?.newPath = unquote(String(line.dropFirst("copy to ".count)))
            } else if line.hasPrefix("old mode ") {
                file?.modeChange = String(line.dropFirst("old mode ".count))
            } else if line.hasPrefix("new mode "), let old = file?.modeChange {
                file?.modeChange = "\(old) → \(line.dropFirst("new mode ".count))"
            } else if line.hasPrefix("--- ") {
                let path = filePath(String(line.dropFirst(4)), prefix: "a/")
                if path == nil { file?.change = .added; file?.oldPath = nil } else if file?.change != .renamed && file?.change != .copied { file?.oldPath = path }
            } else if line.hasPrefix("+++ ") {
                let path = filePath(String(line.dropFirst(4)), prefix: "b/")
                if path == nil { file?.change = .deleted; file?.newPath = nil } else if file?.change != .renamed && file?.change != .copied { file?.newPath = path }
            } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                file?.isBinary = true
                if line.hasPrefix("Binary files /dev/null and ") { file?.change = .added; file?.oldPath = nil }
                if line.hasSuffix(" and /dev/null differ") { file?.change = .deleted; file?.newPath = nil }
            }
        }
        flushFile()
        return files
    }

    /// A hunk has all its lines once both counts are reached; a blank line after that is not part of it.
    private static func isHunkComplete(_ hunk: DiffHunk) -> Bool {
        let old = hunk.lines.filter { $0.kind == .context || $0.kind == .removed }.count
        let new = hunk.lines.filter { $0.kind == .context || $0.kind == .added }.count
        return old >= hunk.oldCount && new >= hunk.newCount
    }

    /// `@@ -1,24 +1,18 @@ export function CheckoutForm`
    static func hunkHeader(_ line: String) -> DiffHunk? {
        guard let regex = try? NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?(.*)$"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return nil }
        func group(_ i: Int) -> String? {
            Range(match.range(at: i), in: line).map { String(line[$0]) }
        }
        return DiffHunk(
            oldStart: Int(group(1) ?? "") ?? 0, oldCount: group(2).flatMap(Int.init) ?? 1,
            newStart: Int(group(3) ?? "") ?? 0, newCount: group(4).flatMap(Int.init) ?? 1,
            section: group(5) ?? "", lines: [])
    }

    /// `--- a/path` or `+++ b/path`; nil for `/dev/null`. Git ends a name with spaces in a tab.
    static func filePath(_ raw: String, prefix: String) -> String? {
        var text = raw
        if let tab = text.firstIndex(of: "\t") { text = String(text[..<tab]) }
        if text == "/dev/null" { return nil }
        text = unquote(text)
        if text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        return text
    }

    /// The paths in `diff --git a/x b/y`. Only reliable when both are the same or quoted; renames and
    /// added/deleted files correct them from the lines that follow.
    static func gitHeaderPaths(_ rest: String) -> (String?, String?) {
        if rest.hasPrefix("\"") {
            let (first, remainder) = quotedPrefix(rest)
            var second = remainder.trimmingCharacters(in: .whitespaces)
            second = unquote(second)
            return (strip(first, "a/"), strip(second, "b/"))
        }
        // `a/P b/P`: equal halves.
        let count = rest.count
        if count >= 5, (count - 5) % 2 == 0 {
            let half = (count - 5) / 2
            let a = String(rest.prefix(2 + half))
            let b = String(rest.suffix(2 + half))
            if a.hasPrefix("a/"), b.hasPrefix("b/"), a.dropFirst(2) == b.dropFirst(2) {
                return (String(a.dropFirst(2)), String(b.dropFirst(2)))
            }
        }
        if let range = rest.range(of: " b/") {
            return (strip(String(rest[..<range.lowerBound]), "a/"), String(rest[range.upperBound...]))
        }
        return (nil, nil)
    }

    private static func strip(_ text: String, _ prefix: String) -> String {
        text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    /// Splits off a leading C-style quoted string.
    private static func quotedPrefix(_ text: String) -> (String, String) {
        var escaped = false
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let c = text[index]
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { break }
            index = text.index(after: index)
        }
        guard index < text.endIndex else { return (unquote(text), "") }
        let end = text.index(after: index)
        return (unquote(String(text[..<end])), String(text[end...]))
    }

    /// Undoes git's C-style quoting (`"caf\303\251 \"x\""`); plain text stays as it is.
    static func unquote(_ text: String) -> String {
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
        let inner = Array(text.utf8.dropFirst().dropLast())
        var bytes: [UInt8] = []
        var i = 0
        while i < inner.count {
            let b = inner[i]
            guard b == UInt8(ascii: "\\"), i + 1 < inner.count else {
                bytes.append(b)
                i += 1
                continue
            }
            let next = inner[i + 1]
            switch next {
            case UInt8(ascii: "n"): bytes.append(10); i += 2
            case UInt8(ascii: "t"): bytes.append(9); i += 2
            case UInt8(ascii: "r"): bytes.append(13); i += 2
            case UInt8(ascii: "a"): bytes.append(7); i += 2
            case UInt8(ascii: "b"): bytes.append(8); i += 2
            case UInt8(ascii: "f"): bytes.append(12); i += 2
            case UInt8(ascii: "v"): bytes.append(11); i += 2
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = 0
                var j = i + 1
                while j < inner.count, j < i + 4, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(inner[j]) {
                    value = value * 8 + Int(inner[j] - UInt8(ascii: "0"))
                    j += 1
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
                i = j
            default:
                bytes.append(next)
                i += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
