import SwiftUI
import KestrelCore

/// The Gesprek tab: messages, collapsed tool calls, collapsible thinking and notices.
struct ConversationView: View {
    var runtime: SessionRuntime
    var session: Session
    /// Paths in tool calls are shown relative to this folder.
    var worktreePath: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    let items = runtime.conversation.items
                    if items.isEmpty && !runtime.turnActive {
                        Text("Nog geen berichten.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                    }
                    let waiting = Set(runtime.pending.compactMap(\.toolUseId))
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        // A call that waits for the user is shown as its card below.
                        if !isWaiting(item, on: waiting) {
                            row(item, startsReply: startsReply(at: index, in: items))
                                .id(item.id)
                        }
                    }
                    ForEach(Array(runtime.pending.enumerated()), id: \.element.requestId) { index, record in
                        RequestCard(record: record, session: session, worktreePath: worktreePath)
                            .environment(\.isPrimaryRequest, index == 0)
                            .padding(.leading, 32)
                    }
                    if let pause = session.pause {
                        PausedCard(session: session, pause: pause)
                            .padding(.leading, 32)
                    }
                    if runtime.turnActive && runtime.pending.isEmpty {
                        BusyRow(since: runtime.turnStartedAt)
                    } else if !runtime.turnActive && !runtime.backgroundAgents.isEmpty {
                        BackgroundRow(agents: runtime.backgroundAgents)
                    }
                    ForEach(Array(runtime.outbox.enumerated()), id: \.offset) { _, message in
                        UserMessageRow(text: message.text, images: message.images, waiting: true)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: runtime.conversation.items.count) { scroll(proxy) }
            .onChange(of: runtime.turnActive) { scroll(proxy) }
            .onChange(of: runtime.pending.count) { scroll(proxy) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func isWaiting(_ item: ConversationItem, on toolUseIds: Set<String>) -> Bool {
        guard case .tool(let call) = item.kind else { return false }
        return !call.isFinished && toolUseIds.contains(call.id)
    }

    /// Claude's avatar goes on the first assistant row after a user message or notice.
    private func startsReply(at index: Int, in items: [ConversationItem]) -> Bool {
        guard index > 0 else { return true }
        switch items[index - 1].kind {
        case .user, .notice: return true
        default: return false
        }
    }

    @ViewBuilder private func row(_ item: ConversationItem, startsReply: Bool) -> some View {
        switch item.kind {
        case .user(let text, let images):
            UserMessageRow(text: text, images: images)
        case .assistant(let text):
            ReplyRow(showsAvatar: startsReply) { MarkdownText(text: text) }
        case .thinking(let text):
            ReplyRow(showsAvatar: startsReply) { ThinkingRow(text: text) }
        case .tool(let call) where call.name == "AskUserQuestion" && call.isFinished:
            ReplyRow(showsAvatar: startsReply) { AnsweredQuestionsRow(call: call) }
        case .tool(let call) where call.name == "ExitPlanMode":
            ReplyRow(showsAvatar: startsReply) { PlanRow(call: call) }
        case .tool(let call):
            ReplyRow(showsAvatar: startsReply) { ToolCallRow(call: call, worktreePath: worktreePath) }
        case .notice(let notice):
            NoticeRow(notice: notice)
        }
    }
}

private struct UserMessageRow: View {
    var text: String
    var images: [PromptImage] = []
    var waiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !images.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(images) { image in
                        PromptImageThumbnail(image: image, size: 96)
                    }
                }
                .padding(.bottom, text.isEmpty ? 0 : 4)
            }
            if !text.isEmpty {
                Text(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if waiting {
                Label("Wordt verstuurd zodra de beurt klaar is", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .opacity(waiting ? 0.7 : 1)
        .padding(.top, 6)
    }
}

/// Indents Claude's side of the conversation, with the avatar on the first row of a reply.
private struct ReplyRow<Content: View>: View {
    var showsAvatar: Bool
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if showsAvatar {
                    Text("C")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.signalOrange.gradient, in: Circle())
                } else {
                    Color.clear.frame(width: 22, height: 1)
                }
            }
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ThinkingRow: View {
    var text: String
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Label("Denkt na", systemImage: "brain")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// One tool call: a single line, expanded on click with its input and result.
struct ToolCallRow: View {
    var call: ToolCall
    var worktreePath: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    statusIcon.frame(width: 14)
                    Text(call.name).fontWeight(.semibold)
                    Text(summary)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.callout)
            .help(call.summary)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    CodeBox(text: inputText, caption: String(localized: "Invoer"))
                    if let result = call.result {
                        CodeBox(text: Self.clip(result), caption: call.isError ? String(localized: "Fout") : String(localized: "Resultaat"), isError: call.isError)
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
    }

    @ViewBuilder private var statusIcon: some View {
        if !call.isFinished {
            ProgressView().controlSize(.mini)
        } else if call.isError {
            Image(systemName: "xmark").foregroundStyle(.signalRed)
        } else {
            Image(systemName: "checkmark").foregroundStyle(.signalGreen)
        }
    }

    private var summary: String {
        let text = call.summary
        let prefix = worktreePath.hasSuffix("/") ? worktreePath : worktreePath + "/"
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    /// "214 regels" for a read, "loopt…" while busy.
    private var detail: String? {
        guard let result = call.result else { return String(localized: "loopt…") }
        if call.isError { return String(localized: "fout") }
        let lines = result.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > 1 ? String(localized: "\(lines) regels") : nil
    }

    private var inputText: String {
        if let command = call.input["command"]?.string { return command }
        return call.input.prettyText
    }

    static func clip(_ text: String, lines: Int = 80) -> String {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard all.count > lines else { return text }
        return all.prefix(lines).joined(separator: "\n") + "\n" + String(localized: "… nog \(all.count - lines) regels")
    }
}

/// A finished `AskUserQuestion`: the questions with the answers given.
private struct AnsweredQuestionsRow: View {
    var call: ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let answers = call.answeredQuestions
            if answers.isEmpty {
                Label(call.isError ? "Vraag niet beantwoord" : "Vraag beantwoord", systemImage: call.isError ? "xmark" : "checkmark")
                    .foregroundStyle(.secondary)
                if call.isError, let result = call.result {
                    Text(result).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } else {
                ForEach(Array(answers.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark").foregroundStyle(.signalGreen).font(.caption)
                        Text(pair.question).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                        Text(pair.answer).fontWeight(.medium)
                    }
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}

/// An `ExitPlanMode` call: the plan, collapsed, with what became of it.
private struct PlanRow: View {
    var call: ToolCall
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DisclosureGroup(isExpanded: $expanded) {
                MarkdownText(text: call.input["plan"]?.string ?? "")
                    .padding(.top, 6)
            } label: {
                Label(title, systemImage: icon)
                    .foregroundStyle(color)
            }
            if call.isError, let result = call.result, !result.isEmpty {
                Text(result).font(.caption).foregroundStyle(.secondary).lineLimit(3).padding(.leading, 18)
            }
        }
        .font(.callout)
    }

    private var title: String {
        if !call.isFinished { return String(localized: "Plan wacht op akkoord") }
        return call.isError ? String(localized: "Plan niet uitgevoerd") : String(localized: "Plan goedgekeurd")
    }

    private var icon: String {
        if !call.isFinished { return "list.bullet.clipboard" }
        return call.isError ? "arrow.uturn.backward" : "checkmark.seal"
    }

    private var color: Color {
        call.isFinished && !call.isError ? .signalGreen : .secondary
    }
}

struct CodeBox: View {
    var text: String
    var caption: String?
    var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let caption {
                Text(caption).font(.caption).foregroundStyle(isError ? .signalRed : .secondary)
            }
            ScrollView(.horizontal) {
                Text(text.isEmpty ? String(localized: "(leeg)") : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

private struct NoticeRow: View {
    var notice: ConversationItem.Notice

    var body: some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
    }

    private var text: String {
        switch notice {
        case .interrupted: String(localized: "Onderbroken")
        case .resumed: String(localized: "Hervat na het afsluiten van Kestrel: Claude gaat verder waar het gebleven was.")
        case .error(let message): message
        case .info(let message): message
        case .blocked(let action, let reason):
            reason.map { String(localized: "Auto mode hield \(action) tegen: \($0). Claude gaat verder zonder.") }
                ?? String(localized: "Auto mode hield \(action) tegen. Claude gaat verder zonder.")
        }
    }

    private var icon: String {
        switch notice {
        case .interrupted: "pause.circle"
        case .resumed: "arrow.clockwise.circle"
        case .error: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        case .blocked: "hand.raised.slash"
        }
    }

    private var color: Color {
        switch notice {
        case .error: .signalRed
        case .blocked: .signalOrange
        default: .secondary
        }
    }
}

/// "Claude is bezig… 0:41", ticking.
private struct BusyRow: View {
    var since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Claude is bezig…")
                if let since {
                    Text(Self.clock(context.date.timeIntervalSince(since)))
                        .monospacedDigit()
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.leading, 32)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Subagents that still work after the turn; Claude continues by itself when they are done.
private struct BackgroundRow: View {
    var agents: [BackgroundTaskInfo]

    private var names: [String] { agents.compactMap { $0.description ?? $0.subagentType } }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if agents.count == 1 {
                Text("1 agent werkt op de achtergrond…")
            } else {
                Text("\(agents.count) agents werken op de achtergrond…")
            }
            if !names.isEmpty {
                Text(names.joined(separator: ", "))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.leading, 32)
    }
}

/// Claude's markdown: paragraphs and lists with inline styling, headings and code blocks.
struct MarkdownText: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let paragraph):
                    Text(Self.inline(paragraph))
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let level, let heading):
                    Text(Self.inline(heading))
                        .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                        .padding(.top, 2)
                case .code(_, let code):
                    CodeBox(text: code)
                case .rule:
                    Divider()
                }
            }
        }
        .textSelection(.enabled)
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
