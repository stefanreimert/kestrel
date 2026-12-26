import Foundation

/// The file that a call of a connection names to save its result in.
///
/// A server can say of a tool that it only reads while the tool writes a file when asked to: Playwright does so for a
/// screenshot and for the text of a page with `filename`, over a file that is there (NOTES, *Playwright in het echt*).
/// `mcp_status` does not say what an argument is for, so its name tells. A plain `path` is where a tool reads, such as a
/// file of a repo on GitHub; a server that saves to one says itself that the tool does more than read.
enum SavedFile {
    /// Its name as the call gives it, also deeper in the arguments; nil when the call names none.
    static func name(in input: JSONValue) -> String? {
        if let list = input.array { return list.lazy.compactMap(name(in:)).first }
        return input.object?.sorted { $0.key < $1.key }.lazy.compactMap { key, value in
            strings(value).first { saves(key, to: $0) } ?? name(in: value)
        }.first
    }

    private static func strings(_ value: JSONValue) -> [String] {
        (value.array ?? [value]).compactMap(\.string).filter { !$0.allSatisfy(\.isWhitespace) }
    }

    private static func saves(_ key: String, to value: String) -> Bool {
        // `fileName`, `file_name` and `filename` are the same to a server.
        let key = key.lowercased().filter(\.isLetter)
        if key.contains("filename") || key.hasPrefix("saveto") || key.hasPrefix("writeto") { return true }
        guard ["save", "write", "output", "outfile", "outpath", "outdir", "download", "export", "dest"].contains(where: key.contains) else {
            return false
        }
        // `outputFormat: "json"` and `destination: "Utrecht"` are no file.
        return ["file", "path", "dir", "folder"].contains(where: key.contains) || isPath(value)
    }

    private static func isPath(_ value: String) -> Bool {
        if value.hasPrefix("file://") { return true }
        guard !value.contains("://"), !value.contains(where: \.isNewline) else { return false }
        return ["/", "~/", "./", "../"].contains(where: value.hasPrefix) || value.contains(/\.[A-Za-z0-9]{1,8}$/)
    }
}
