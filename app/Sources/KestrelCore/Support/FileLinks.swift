import Darwin
import Foundation

/// A file that a text names and that is there, with the line when the text gives one ("src/a.swift:12").
public struct FileLink: Sendable, Equatable {
    public var url: URL
    public var line: Int?

    public init(url: URL, line: Int? = nil) {
        self.url = url
        self.line = line
    }

    /// The link as a URL for attributed text: the file, with the line as "#L12".
    public var address: URL {
        guard let line, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = "L\(line)"
        return components.url ?? url
    }

    /// Reads `address` back; nil when it is no file.
    public init?(address: URL) {
        guard address.isFileURL else { return nil }
        url = URL(fileURLWithPath: address.path)
        line = address.fragment.flatMap { $0.hasPrefix("L") ? Int($0.dropFirst()) : nil }
    }
}

/// Finds the files that a text names (Besluiten, *Klikbare bestanden*). A name counts only when the file is there, so
/// text that merely looks like a path stays text.
public struct FileFinder: Sendable, Equatable {
    /// Where a relative name is looked up, in this order.
    public var folders: [String]
    public var home: String

    public init(folders: [String], home: String = NSHomeDirectory()) {
        self.folders = folders.filter { !$0.isEmpty }
        self.home = home
    }

    public struct Match: Sendable, Equatable {
        public var range: Range<String.Index>
        public var link: FileLink
    }

    /// The file `name` stands for: "request.md", "docs/request.md:12", "~/a.md", "src/a.ts#L4" or a `file:` URL. Only a
    /// regular file counts, never a folder or a device.
    public func file(_ name: String) -> FileLink? {
        guard !name.isEmpty, name.utf8.count < Int(PATH_MAX), !name.contains("\0") else { return nil }
        if name.hasPrefix("file:") {
            guard let url = URL(string: name), let link = FileLink(address: url), Self.isFile(link.url.path) else { return nil }
            return link
        }
        guard !name.contains("://") else { return nil }
        if let path = existing(name) { return FileLink(url: URL(fileURLWithPath: path)) }
        guard let match = name.wholeMatch(of: /(.+?)(?::(\d{1,9})(?:[:-]\d+)?|#L(\d{1,9})(?:-L?\d+)?)/),
              let path = existing(String(match.1)) else { return nil }
        return FileLink(url: URL(fileURLWithPath: path), line: (match.2 ?? match.3).flatMap { Int($0) })
    }

    /// The files named in `text`. In `prose` a name needs a "." or a "/", so that the word "license" is not the file
    /// `LICENSE`; in code and in a terminal every word may be a file.
    public func matches(in text: String, prose: Bool = false) -> [Match] {
        text.split(whereSeparator: Self.endsWord).flatMap { matches(word: $0, prose: prose) }
    }

    /// The file named at `index`, for a click in a terminal.
    public func match(in text: String, at index: String.Index) -> Match? {
        guard index < text.endIndex, !Self.endsWord(text[index]) else { return nil }
        let start = text[..<index].lastIndex(where: Self.endsWord).map { text.index(after: $0) } ?? text.startIndex
        let end = text[index...].firstIndex(where: Self.endsWord) ?? text.endIndex
        return matches(word: text[start..<end], prose: false).first { $0.range.contains(index) }
    }

    // MARK: Words

    /// What never belongs to a name here. A name with a space is only found when it is the whole of `file(_:)`.
    private static func endsWord(_ character: Character) -> Bool {
        character.isWhitespace || "\"'`<>|“”‘’«»│".contains(character)
    }

    /// Around a name in a sentence, a list or a log.
    private static let opening: Set<Character> = ["(", "[", "{", "*", "_", ",", ";", ":", "="]
    private static let closing: Set<Character> = [")", "]", "}", "*", "_", ",", ";", ":", "=", ".", "!", "?", "…"]
    /// Between names: "Read(a.md)", "--file=a.md", "a.md,b.md", "a.ts:import". They can also be part of one, as in
    /// "app/[id]/page.tsx", so the whole word goes first.
    private static let between: Set<Character> = ["(", ")", "[", "]", "{", "}", ",", ";", ":", "="]

    private func matches(word: Substring, prose: Bool) -> [Match] {
        guard word.utf8.count < Int(PATH_MAX), !word.contains("://") || word.contains("file://") else { return [] }
        if prose, !word.contains(where: { $0 == "." || $0 == "/" }) { return [] }
        if let link = file(String(word)) { return [Match(range: word.startIndex..<word.endIndex, link: link)] }
        var name = word
        while let first = name.first, Self.opening.contains(first) { name.removeFirst() }
        while let last = name.last, Self.closing.contains(last) { name.removeLast() }
        if name.count < word.count, let link = file(String(name)) {
            return [Match(range: name.startIndex..<name.endIndex, link: link)]
        }
        let pieces = name.split(whereSeparator: Self.between.contains)
        guard pieces.count > 1 else { return [] }
        return pieces.compactMap { piece in
            if prose, !piece.contains(where: { $0 == "." || $0 == "/" }) { return nil }
            guard var link = file(String(piece)) else { return nil }
            var end = piece.endIndex
            // "a.ts:12:import": grep puts the line behind the name.
            if let line = name[end...].prefixMatch(of: /:(\d{1,9})(?!\w)/) {
                link.line = Int(line.1)
                end = line.range.upperBound
            }
            return Match(range: piece.startIndex..<end, link: link)
        }
    }

    // MARK: Disk

    /// The folder `name` stands for, for a click in a terminal on "./docs".
    public func folder(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.count < Int(PATH_MAX), !name.contains("\0") else { return nil }
        return paths(name).first { Self.type($0) == S_IFDIR }
    }

    private func existing(_ name: String) -> String? {
        guard let path = paths(name).first(where: Self.isFile) else { return nil }
        let short = Self.withoutDots(path)
        return Self.isFile(short) ? short : path
    }

    private func paths(_ name: String) -> [String] {
        let path = PathFormatting.expand(name, home: home)
        return path.hasPrefix("/") ? [path] : folders.map { $0.hasSuffix("/") ? $0 + path : $0 + "/" + path }
    }

    /// "/a/./b/../c" → "/a/c", and otherwise as the caller wrote it: Foundation would also take "/private" off.
    private static func withoutDots(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func isFile(_ path: String) -> Bool { type(path) == S_IFREG }

    private static func type(_ path: String) -> mode_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }
}

/// What a file holds, for showing it read-only.
public enum FileContents: Sendable, Equatable {
    /// `isCut`: only the first part of a long file.
    case text(String, isCut: Bool)
    /// Not text, such as an image.
    case binary
    case unreadable

    public static func read(_ url: URL, limit: Int = 1024 * 1024) -> FileContents {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) ?? Data() else { return .unreadable }
        // Like git: a NUL near the start means it is no text.
        if data.prefix(8000).contains(0) { return .binary }
        guard data.count > limit else { return .text(String(decoding: data, as: UTF8.self), isCut: false) }
        // Cut at a line, not in the middle of a character.
        let part = data.prefix(limit)
        let end = part.lastIndex(of: UInt8(ascii: "\n")) ?? part.endIndex
        return .text(String(decoding: part[..<end], as: UTF8.self), isCut: true)
    }

    /// Whether opening this file with its own app could run it: a script or a program, or a file such as `.command`.
    public static func mayRun(_ url: URL) -> Bool {
        let runs: Set<String> = [
            "action", "applescript", "command", "inetloc", "jar", "mobileconfig", "pkg", "mpkg", "scpt", "terminal",
            "tool", "url", "webloc", "workflow",
        ]
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return false }
        return runs.contains(url.pathExtension.lowercased()) || access(url.path, X_OK) == 0
    }
}
