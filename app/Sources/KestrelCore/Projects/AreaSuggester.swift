import Foundation

/// An area *Nieuw project* proposes in step 2: a name and the folders it was found in, ticked or not.
public struct AreaSuggestion: Sendable, Equatable, Identifiable {
    public struct Folder: Sendable, Hashable {
        /// Root of the repo the folder is in (its repo may not be linked yet).
        public var repo: URL
        /// Relative to the repo's root, e.g. `src/users`.
        public var path: String

        public init(repo: URL, path: String) {
            self.repo = repo
            self.path = path
        }
    }

    public var name: String
    public var folders: [Folder]
    /// Files in all folders together; the suggestions come with the biggest first.
    public var fileCount: Int
    /// Ticked: a folder with a name like `shared` or `utils` is probably no area of its own.
    public var selected: Bool

    public var id: String { name.lowercased() }

    public init(name: String, folders: [Folder], fileCount: Int, selected: Bool) {
        self.name = name
        self.folders = folders
        self.fileCount = fileCount
        self.selected = selected
    }
}

/// Proposes areas from the folders of a project's repos (PLAN, fase 7 task 2).
///
/// It looks for *source folders* (`src`, `api`, `app`, `packages`, `internal`, …, up to three levels deep) and takes
/// the folders right under them, with at least `minimumFiles` tracked files, as areas. Folders with the same name in
/// several source folders or repos (`src/users` and `api/users`) become one area. A folder under a source folder that
/// is a source folder itself (`app/Sources`) is looked into instead. Without source folders it falls back to the
/// folders at the top of the repo.
public enum AreaSuggester {
    /// Folder names that usually hold the parts of a program.
    static let sourceFolders: Set<String> = [
        "src", "source", "sources", "api", "app", "apps", "lib", "libs", "packages", "services", "modules",
        "features", "domains", "domain", "server", "client", "backend", "frontend", "web", "internal", "pkg",
    ]
    /// Folder names that are usually not an area: suggested, but not ticked.
    static let generic: Set<String> = [
        "shared", "common", "core", "util", "utils", "helpers", "lib", "libs", "types", "config", "configs",
        "constants", "test", "tests", "__tests__", "spec", "specs", "fixtures", "mocks", "assets", "static", "public",
        "styles", "resources", "scripts", "docs", "components", "hooks", "ui", "i18n", "locales", "generated",
    ]
    /// Folders that never hold an area: vendored, generated or tooling.
    static let skipped: Set<String> = [
        "node_modules", "vendor", "pods", "third_party", "thirdparty", "dist", "build", ".build", "out", "target",
        "coverage", "deriveddata", ".github", ".claude", ".vscode", ".idea",
    ]
    static let maximumDepth = 3

    /// Suggestions for the tracked files of each repo (paths relative to the repo's root), biggest first.
    public static func suggest(_ repos: [(repo: URL, files: [String])], minimumFiles: Int = 3,
                               limit: Int = 12) -> [AreaSuggestion] {
        var byName: [String: AreaSuggestion] = [:]
        var order: [String] = []
        for (repo, files) in repos {
            for (folder, count) in candidates(files: files, minimumFiles: minimumFiles) {
                let last = (folder as NSString).lastPathComponent
                let name = displayName(for: last)
                let key = name.lowercased()
                if byName[key] == nil {
                    order.append(key)
                    byName[key] = AreaSuggestion(name: name, folders: [], fileCount: 0,
                                                 selected: !generic.contains(last.lowercased()))
                }
                byName[key]?.folders.append(.init(repo: repo, path: folder))
                byName[key]?.fileCount += count
            }
        }
        let all = order.compactMap { byName[$0] }
        return all.enumerated()
            .sorted { lhs, rhs in
                lhs.element.fileCount != rhs.element.fileCount
                    ? lhs.element.fileCount > rhs.element.fileCount : lhs.offset < rhs.offset
            }
            .map(\.element)
            .prefix(limit)
            .map { $0 }
    }

    /// Folders of one repo that could be an area, with their number of files.
    static func candidates(files: [String], minimumFiles: Int) -> [(folder: String, count: Int)] {
        // Files per folder, counted for every folder above them too.
        var counts: [String: Int] = [:]
        var children: [String: Set<String>] = [:]
        for file in files {
            let parts = file.split(separator: "/").map(String.init)
            guard parts.count > 1 else { continue }
            let folders = parts.dropLast()
            if folders.contains(where: { skipped.contains($0.lowercased()) }) { continue }
            var path = ""
            for part in folders {
                let parent = path
                path = path.isEmpty ? part : path + "/" + part
                counts[path, default: 0] += 1
                children[parent, default: []].insert(path)
            }
        }
        func isSource(_ folder: String) -> Bool {
            sourceFolders.contains((folder as NSString).lastPathComponent.lowercased())
        }
        func depth(_ folder: String) -> Int { folder.split(separator: "/").count }

        // Source folders at the top levels; one inside another counts only through the outer one.
        let all = counts.keys.filter { isSource($0) && depth($0) <= maximumDepth }
        let sources = all.filter { folder in !all.contains { other in other != folder && folder.hasPrefix(other + "/") } }

        var found: [(String, Int)] = []
        var seen: Set<String> = []
        func collect(under source: String) {
            for child in (children[source] ?? []).sorted() {
                if isSource(child), depth(child) <= maximumDepth + 1 {
                    collect(under: child)
                } else if let count = counts[child], count >= minimumFiles, seen.insert(child).inserted {
                    found.append((child, count))
                }
            }
        }
        for source in sources.sorted() { collect(under: source) }
        if found.isEmpty {
            for child in (children[""] ?? []).sorted() where !child.hasPrefix(".") {
                if let count = counts[child], count >= minimumFiles { found.append((child, count)) }
            }
        }
        return found
    }

    /// `users` → `Users`, `ride_planning` → `Ride planning`; names with capitals stay as they are.
    static func displayName(for folder: String) -> String {
        guard folder == folder.lowercased() else { return folder }
        let words = folder.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

extension AreaSuggester {
    /// Suggestions for the checkouts of a new project's repos, read with `git ls-files`.
    public static func suggest(repos: [URL], git: GitService) async -> [AreaSuggestion] {
        var input: [(repo: URL, files: [String])] = []
        for repo in repos {
            input.append((repo, (try? await git.trackedFiles(repo)) ?? []))
        }
        return suggest(input)
    }
}
