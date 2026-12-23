import Foundation

/// A tool call with its result once it arrives.
public struct ToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    public var input: JSONValue
    public var result: String?
    /// What it showed, such as a screenshot. Only in memory: Claude Code's transcript has it.
    public var images: [PromptImage] = []
    /// How many images it showed, also when they are no longer in memory (`Conversation.keptImageSteps`).
    public var imageCount = 0
    public var isError: Bool
    /// What the CLI told besides the result text: the change of an edit (`ToolDetails`).
    public var details: ToolDetails?
    /// When the call and its result came in; only for live events, not for a conversation read from a transcript.
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(
        id: String, name: String, input: JSONValue, result: String? = nil, isError: Bool = false,
        details: ToolDetails? = nil, startedAt: Date? = nil, finishedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.input = input
        self.result = result
        self.isError = isError
        self.details = details
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    /// How long the call took, when both moments are known.
    public var duration: TimeInterval? {
        guard let startedAt, let finishedAt else { return nil }
        return finishedAt.timeIntervalSince(startedAt)
    }

    public var isFinished: Bool { result != nil }

    /// The answers of a finished `AskUserQuestion`, from its result text
    /// (`The user answered: "<vraag>"="<antwoord>", …`).
    public var answeredQuestions: [(question: String, answer: String)] {
        guard name == "AskUserQuestion", let result, !isError else { return [] }
        guard let regex = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)"="((?:[^"\\]|\\.)*)""#) else { return [] }
        let range = NSRange(result.startIndex..., in: result)
        return regex.matches(in: result, range: range).compactMap { match in
            guard let q = Range(match.range(at: 1), in: result), let a = Range(match.range(at: 2), in: result) else { return nil }
            return (String(result[q]), String(result[a]))
        }
    }

    /// `Bash(npm test)`, `Read(src/a.swift)`, or the bare name when there is nothing to add.
    public var activity: String {
        let detail = summary
        let name = name.hasPrefix("mcp__") ? (name.components(separatedBy: "__").last ?? name) : name
        guard !detail.isEmpty else { return name }
        let short = detail.count > 80 ? String(detail.prefix(79)) + "…" : detail
        return "\(name)(\(short))"
    }

    /// The one thing that says what the call does: the command, file, pattern or URL.
    public var summary: String {
        for key in ["command", "file_path", "notebook_path", "path", "pattern", "url", "query", "skill", "description", "prompt"] {
            if let value = input[key]?.string, !value.isEmpty {
                return value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
            }
        }
        return ""
    }
}

/// One row of the conversation view.
public struct ConversationItem: Identifiable, Sendable, Equatable {
    public enum Notice: Sendable, Equatable {
        /// The user stopped the turn (interrupt or SIGINT).
        case interrupted
        /// Kestrel continued a turn that was cut off by quitting the app or a limit.
        case resumed
        case error(String)
        case info(String)
        /// Auto mode's classifier blocked a tool call: what it was (`Bash(rm -rf build)`) and why.
        case blocked(action: String, reason: String?)
        /// Claude Code summarized the conversation (*Samenvatten* or by itself): the context before and after.
        case compacted(Compaction)
    }

    public enum Kind: Sendable, Equatable {
        /// What the user sent: text and the images, which come first.
        case user(String, images: [PromptImage])
        case assistant(String)
        case thinking(String)
        case tool(ToolCall)
        case notice(Notice)
    }

    public let id: Int
    public var kind: Kind
}

/// The conversation of one session, built from the transcript and live stream events.
///
/// Subagent messages (`parent_tool_use_id`) and synthetic messages stay out; they are in the logs.
extension ConversationItem {
    /// The step, when this item is one.
    public var toolCall: ToolCall? {
        if case .tool(let call) = kind { return call }
        return nil
    }
}

public struct Conversation: Sendable, Equatable {
    public private(set) var items: [ConversationItem] = []
    /// Claude's own task list, as its task tools built it up in this conversation.
    public private(set) var tasks = TaskList()
    private var toolIndex: [String: Int] = [:]
    /// Where the steps with images are in `items`, oldest first.
    private var imageSteps: [Int] = []
    private var nextId = 0
    /// An agent in a browser makes a screenshot at every step; only those of the latest steps stay in memory.
    static let keptImageSteps = 100

    public init() {}

    /// The message Kestrel sends to continue a turn that was cut off (NOTES, "Hervatten"), in the app's language.
    public static var continuationMessage: String { continuationMessage(language: Localization.language) }

    static func continuationMessage(language: String) -> String {
        Localization.string(
            "De vorige beurt is onderbroken doordat Kestrel werd afgesloten. Ga verder waar je gebleven was.",
            language: language)
    }

    /// The continuation message in every language, so a transcript from before a language switch still shows it
    /// as a notice.
    static func isContinuationMessage(_ text: String) -> Bool {
        Localization.supported.contains { continuationMessage(language: $0) == text }
    }

    static let interruptMarker = "[Request interrupted by user"

    public var isEmpty: Bool { items.isEmpty }

    /// The last text Claude wrote.
    public var lastAssistantText: String? {
        for item in items.reversed() {
            if case .assistant(let text) = item.kind, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    /// What the session does now, for the tree: the tool call that runs, else the last one, as `Bash(npm test)`.
    public var currentActivity: String? {
        var last: ToolCall?
        for item in items.reversed() {
            guard case .tool(let call) = item.kind else { continue }
            if !call.isFinished { return call.activity }
            if last == nil { last = call }
        }
        return last?.activity
    }

    public mutating func appendUser(_ text: String) {
        appendUser(UserMessage(text: text))
    }

    public mutating func appendUser(_ message: UserMessage) {
        if message.images.isEmpty, Self.isContinuationMessage(message.text) {
            append(.notice(.resumed))
        } else {
            append(.user(message.text, images: message.images))
        }
    }

    public mutating func appendNotice(_ notice: ConversationItem.Notice) {
        append(.notice(notice))
    }

    /// Applies one live event.
    public mutating func apply(_ event: StreamEvent, at now: Date = Date()) {
        switch event {
        case .assistant(let blocks, _, let parent, let model, _):
            guard parent == nil, model != "<synthetic>" else { return }
            for block in blocks { addAssistant(block, at: now) }
        case .user(let blocks, let isReplay, let parent, let details):
            guard parent == nil, !isReplay else { return }
            // The details belong to the one result of the message; with more there is no telling whose they are.
            let single = blocks.count { if case .toolResult = $0 { true } else { false } } == 1
            for block in blocks {
                switch block {
                case .toolResult(let id, let content, let isError, let images):
                    attachResult(id, content, isError, images: images, details: single ? details : nil, at: now)
                case .text(let text) where text.hasPrefix(Self.interruptMarker):
                    addInterrupted()
                default:
                    // The user's own text was added when it was sent.
                    break
                }
            }
        case .permissionDenied(let denial):
            let call = denial.toolUseId.flatMap { toolIndex[$0] }.flatMap { index -> ToolCall? in
                if case .tool(let call) = items[index].kind { return call }
                return nil
            }
            append(.notice(.blocked(action: call?.activity ?? denial.toolName, reason: denial.reason)))
        case .compacted(let compaction):
            append(.notice(.compacted(compaction)))
        case .result(let info):
            if info.wasInterrupted {
                addInterrupted()
            } else if info.isError {
                append(.notice(.error(info.resultText ?? Self.errorText(info))))
            }
        default:
            break
        }
    }

    /// Rebuilds a conversation from transcript entries. `notices` are the lines Kestrel itself wrote in it, which
    /// Claude Code's transcript does not have: each comes back before the first entry after its moment.
    public static func from(transcript entries: [TranscriptEntry], notices: [(at: Date, text: String)] = []) -> Conversation {
        var conversation = Conversation()
        var waiting = notices.sorted { $0.at < $1.at }[...]
        for entry in entries {
            if let moment = entry.timestamp {
                while let notice = waiting.first, notice.at <= moment {
                    conversation.append(.notice(.info(notice.text)))
                    waiting.removeFirst()
                }
            }
            if let compaction = entry.compaction {
                conversation.append(.notice(.compacted(compaction)))
                continue
            }
            switch entry.role {
            case .assistant:
                guard !entry.isSynthetic else { continue }
                for block in entry.blocks { conversation.addAssistant(block) }
            case .user:
                // Images come before the text they belong to (NOTES, "Afbeeldingen en bestanden in een bericht").
                var images: [PromptImage] = []
                let single = entry.blocks.count { if case .toolResult = $0 { true } else { false } } == 1
                for block in entry.blocks {
                    switch block {
                    case .toolResult(let id, let content, let isError, let images):
                        conversation.attachResult(id, content, isError, images: images, details: single ? entry.details : nil)
                    case .text(let text) where text.hasPrefix(interruptMarker):
                        conversation.addInterrupted()
                    case .text(let text):
                        // Command wrappers and reminders the CLI adds start with a tag.
                        guard !entry.isMeta, !text.hasPrefix("<") else { continue }
                        conversation.appendUser(UserMessage(text: text, images: images))
                        images = []
                    case .image(let image):
                        guard !entry.isMeta, let image else { continue }
                        images.append(image)
                    default:
                        break
                    }
                }
                if !images.isEmpty { conversation.appendUser(UserMessage(images: images)) }
            }
        }
        for notice in waiting { conversation.append(.notice(.info(notice.text))) }
        return conversation
    }

    // MARK: Building

    private mutating func addAssistant(_ block: ContentBlock, at now: Date? = nil) {
        switch block {
        case .text(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            append(.assistant(text))
        case .thinking(let text):
            // Thinking can arrive as a signature only, without text.
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            append(.thinking(text))
        case .toolUse(let id, let name, let input):
            if let index = toolIndex[id] {
                if case .tool(var call) = items[index].kind {
                    call.input = input
                    items[index].kind = .tool(call)
                }
                return
            }
            toolIndex[id] = items.count
            append(.tool(ToolCall(id: id, name: name, input: input, startedAt: now)))
        default:
            break
        }
    }

    private mutating func attachResult(_ id: String, _ content: String, _ isError: Bool, images: [PromptImage],
                                       details: ToolDetails? = nil, at now: Date? = nil) {
        guard let index = toolIndex[id], case .tool(var call) = items[index].kind else { return }
        call.result = content
        call.images = images
        call.imageCount = images.count
        call.isError = isError
        call.details = details
        call.finishedAt = now
        items[index].kind = .tool(call)
        tasks.apply(call)
        guard !images.isEmpty else { return }
        imageSteps.append(index)
        guard imageSteps.count > Self.keptImageSteps else { return }
        let first = imageSteps.removeFirst()
        guard case .tool(var oldest) = items[first].kind else { return }
        oldest.images = []
        items[first].kind = .tool(oldest)
    }

    private mutating func addInterrupted() {
        if case .notice(.interrupted)? = items.last?.kind { return }
        append(.notice(.interrupted))
    }

    private mutating func append(_ kind: ConversationItem.Kind) {
        items.append(ConversationItem(id: nextId, kind: kind))
        nextId += 1
    }

    static func errorText(_ info: ResultInfo) -> String {
        switch info.subtype {
        case "error_max_turns": localized("De beurt stopte: het maximale aantal stappen is bereikt.")
        case "error_during_execution": localized("De beurt stopte door een fout.")
        default: localized("De beurt eindigde met een fout (\(info.subtype)).")
        }
    }
}

extension ResultInfo {
    /// The CLI is not logged in or the login no longer works.
    public var isAuthError: Bool {
        guard isError, let text = resultText?.lowercased() else { return false }
        return ["/login", "not logged in", "invalid api key", "oauth token", "authentication_error", "please run claude"]
            .contains { text.contains($0) }
    }
}
