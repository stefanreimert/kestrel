import Foundation

/// One `user` or `assistant` line of a Claude Code transcript, a message the user sent during a turn, or a
/// compaction (`system/compact_boundary`, kept as a meta `user` entry without blocks).
public struct TranscriptEntry: Sendable, Equatable {
    public enum Role: String, Sendable {
        case user, assistant
    }

    public var role: Role
    public var blocks: [ContentBlock]
    public var timestamp: Date?
    /// Messages the CLI makes up itself, such as "No response requested." after an interrupt.
    public var isSynthetic: Bool
    /// Context the CLI adds that the user did not type.
    public var isMeta: Bool
    /// What the CLI told about a tool result besides its text (`toolUseResult`).
    public var details: ToolDetails? = nil
    /// Claude Code summarized the conversation here.
    public var compaction: Compaction? = nil
}

/// Reads the transcripts Claude Code keeps in `~/.claude/projects/` (NOTES, "Hervatten"). Read-only.
public enum TranscriptReader {
    public static func projectsDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    /// The folder name Claude Code uses for a cwd: every non-alphanumeric character becomes `-`.
    public static func folderName(for cwd: String) -> String {
        String(cwd.unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : "-"
        })
    }

    /// The transcript of `sessionId`: first where the cwd says, otherwise in any project folder.
    public static func locate(sessionId: String, cwd: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let projects = projectsDirectory(home: home)
        let fm = FileManager.default
        let fileName = "\(sessionId).jsonl"
        if let cwd {
            for candidate in Set([cwd, (cwd as NSString).resolvingSymlinksInPath, realPath(cwd)].compactMap { $0 }) {
                let url = projects.appendingPathComponent(folderName(for: candidate)).appendingPathComponent(fileName)
                if fm.fileExists(atPath: url.path) { return url }
            }
        }
        let folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let url = folder.appendingPathComponent(fileName)
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// `sidechain`: a subagent's transcript, whose lines all have `isSidechain`; in the main transcript those
    /// lines are skipped.
    public static func read(_ url: URL, sidechain: Bool = false) -> [TranscriptEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text.split(separator: "\n").map(String.init), sidechain: sidechain)
    }

    /// The transcript of a subagent beside the main one: `<session>/subagents/agent-<task_id>.jsonl` (NOTES,
    /// "Agentboom op 2.1.311").
    public static func subagentTranscript(main: URL, taskId: String) -> URL {
        main.deletingPathExtension()
            .appendingPathComponent("subagents", isDirectory: true)
            .appendingPathComponent("agent-\(taskId).jsonl")
    }

    /// How many bytes a transcript has; nil when there is none.
    public static func size(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    public static func parse(_ lines: [String], sidechain: Bool = false) -> [TranscriptEntry] {
        lines.compactMap { line in
            guard let json = JSONValue.parse(line), let type = json["type"]?.string,
                  sidechain || json["isSidechain"]?.bool != true
            else { return nil }
            if type == "attachment" { return queuedMessage(json) }
            if type == "system", json["subtype"]?.string == "compact_boundary" {
                return TranscriptEntry(role: .user, blocks: [], timestamp: json["timestamp"]?.string.flatMap(parseDate),
                                       isSynthetic: false, isMeta: true,
                                       compaction: Compaction(metadata: json["compactMetadata"]))
            }
            guard let role = TranscriptEntry.Role(rawValue: type), let message = json["message"] else { return nil }
            return TranscriptEntry(
                role: role,
                blocks: ContentBlock.blocks(of: message["content"]),
                timestamp: json["timestamp"]?.string.flatMap(parseDate),
                isSynthetic: message["model"]?.string == "<synthetic>",
                // The summary of a compaction reads like a message of the user; the boundary before it says enough.
                isMeta: json["isMeta"]?.bool == true || json["isCompactSummary"]?.bool == true,
                details: ToolDetails(json["toolUseResult"]))
        }
    }

    /// A message the user sent during a turn, which a turn took in: the transcript keeps it as an `attachment` of type
    /// `queued_command`, not as a `user` line (NOTES, "Berichten tijdens een beurt"). Other queued commands, such as
    /// the notice that a background task finished, are not the user's; nor is `forwardedIntent` in a subagent's
    /// transcript, where the CLI passes on what the user told the main agent.
    private static func queuedMessage(_ json: JSONValue) -> TranscriptEntry? {
        guard let attachment = json["attachment"], attachment["type"]?.string == "queued_command",
              (attachment["commandMode"]?.string ?? "prompt") == "prompt", attachment["forwardedIntent"] == nil
        else { return nil }
        let blocks = ContentBlock.blocks(of: attachment["prompt"])
        guard !blocks.isEmpty else { return nil }
        return TranscriptEntry(role: .user, blocks: blocks,
                               timestamp: json["timestamp"]?.string.flatMap(parseDate), isSynthetic: false, isMeta: false)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
