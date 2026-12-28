import Foundation

/// A file of a worktree or checkout, to choose in *Open bestand* (Besluiten, *Open bestand*).
public struct PickableFile: Sendable, Hashable, Identifiable {
    /// Relative to the folder.
    public let path: String
    /// Git leaves it out, such as `.env`.
    public let isIgnored: Bool

    // Worked out once: a search looks at every file at every key.
    let foldedName: String
    let foldedPath: String
    let depth: Int

    public init(path: String, isIgnored: Bool = false) {
        self.path = path
        self.isIgnored = isIgnored
        foldedPath = SearchIndex.normalize(path)
        foldedName = SearchIndex.normalize((path as NSString).lastPathComponent)
        depth = path.utf8.count { $0 == UInt8(ascii: "/") }
    }

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    /// The folder it is in, relative; empty at the top.
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

public enum FilePicker {
    /// Folders with what a tool made or fetched. What git ignores in them is left out.
    static let skipped: Set<String> = [
        ".build", ".git", ".gradle", ".next", ".nuxt", ".venv", "DerivedData", "Pods", "__pycache__", "build",
        "coverage", "dist", "node_modules", "target", "vendor", "venv",
    ]
    /// An ignored folder with more files than this is left out whole: it is output, not something you made.
    static let folderLimit = 200

    /// The files in `folder`: what git tracks, what is new, and what it ignores, such as `.env`.
    public static func files(in folder: URL, git: GitService) async throws -> [PickableFile] {
        let listed = try await git.listedFiles(folder)
        let ignored = try await git.ignoredEntries(folder)
        var seen: Set<String> = []
        var files: [PickableFile] = []
        func add(_ path: String, isIgnored: Bool) {
            // Not a deleted file, a submodule or a nested checkout: only what can be read.
            guard !seen.contains(path), isFile(folder.appendingPathComponent(path)) else { return }
            seen.insert(path)
            files.append(PickableFile(path: path, isIgnored: isIgnored))
        }
        for path in listed where !path.split(separator: "/").contains("node_modules") {
            add(path, isIgnored: false)
        }
        for entry in ignored {
            if entry.hasSuffix("/") {
                for path in contents(of: String(entry.dropLast()), in: folder) { add(path, isIgnored: true) }
            } else {
                add(entry, isIgnored: true)
            }
        }
        return files
    }

    /// The files in an ignored folder; none when it is one of `skipped`, a checkout of its own or too large.
    private static func contents(of relative: String, in root: URL) -> [String] {
        let parts = relative.split(separator: "/").map(String.init)
        let directory = root.appendingPathComponent(relative)
        guard !parts.contains(where: skipped.contains), !isCheckout(directory),
              let walker = FileManager.default.enumerator(atPath: directory.path) else { return [] }
        var found: [String] = []
        var visited = 0
        while let name = walker.nextObject() as? String {
            visited += 1
            if walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if skipped.contains((name as NSString).lastPathComponent) || isCheckout(directory.appendingPathComponent(name)) {
                    walker.skipDescendants()
                }
            } else {
                found.append(relative + "/" + name)
            }
            if found.count > folderLimit || visited > folderLimit * 10 { return [] }
        }
        return found
    }

    private static func isCheckout(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path)
    }

    private static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// The best matches. Every word of the query must be in the path; a match in the name counts most. Without a query
    /// the files at the top come first, the ignored ones before the others.
    public static func search(_ query: String, in files: [PickableFile], limit: Int = 50) -> [PickableFile] {
        let words = SearchIndex.normalize(query).split(separator: " ").map(String.init)
        var scored: [(file: PickableFile, score: Int)] = []
        for file in files {
            if let score = score(file, words: words) { scored.append((file, score)) }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.file.depth != rhs.file.depth { return lhs.file.depth < rhs.file.depth }
            if words.isEmpty {
                if lhs.file.isIgnored != rhs.file.isIgnored { return lhs.file.isIgnored }
            } else if lhs.file.foldedName.count != rhs.file.foldedName.count {
                return lhs.file.foldedName.count < rhs.file.foldedName.count
            }
            return lhs.file.foldedPath < rhs.file.foldedPath
        }
        return scored.prefix(limit).map(\.file)
    }

    private static func score(_ file: PickableFile, words: [String]) -> Int? {
        // "env" is the whole name of ".env".
        let bare = String(file.foldedName.drop { $0 == "." })
        var total = 0
        for word in words {
            let inName = max(SearchIndex.titleScore(file.foldedName, word: word), SearchIndex.titleScore(bare, word: word))
            if inName > 0 {
                total += inName
            } else if file.foldedPath.contains(word) {
                total += 20
            } else {
                return nil
            }
        }
        return total
    }
}
