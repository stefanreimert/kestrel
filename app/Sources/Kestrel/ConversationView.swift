import SwiftUI
import KestrelCore

/// The *Claude* tab: what Claude does, as in the terminal. Your messages after ">", Claude's text and
/// steps after "⏺" with the CLI's names, what a step gave after "⎿" (the change with its line numbers, the first
/// lines of output, the task list), quiet steps folded into one line in words, and the cards for questions and plans
/// in between.
struct ConversationView: View {
    var runtime: SessionRuntime
    var session: Session
    /// Paths in tool calls are shown relative to this folder.
    var worktreePath: String
    /// *Open de terminal* on the error card.
    var openTerminal: () -> Void = {}
    /// Who gave the first message, when it was not you: the main agent that delegated to this agent.
    var assignedBy: MessageSender?
    /// A view of its own for a tool call, e.g. the card of `propose_agent` in the project chat; nil = the usual row.
    var toolRow: ((ToolCall) -> AnyView?)?
    /// What the conversation says while it is empty.
    var emptyText: LocalizedStringKey = "Nog geen berichten."
    /// A waiting message you took back (*Intrekken*): it goes back to the input field.
    var onWithdrawn: (UserMessage) -> Void = { _ in }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    let items = runtime.conversation.items
                    if items.isEmpty && !runtime.turnActive && session.status != .failed {
                        Text(emptyText)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                    }
                    let waiting = Set(runtime.pending.compactMap(\.toolUseId))
                    // A call that waits for the user is shown as its card below.
                    let shown = items.filter { !isWaiting($0, on: waiting) }
                    ConversationRows(items: shown, worktreePath: worktreePath, sender: { item, sender in
                        let assignment = assignedBy != nil && item.id == runtime.conversation.firstUserItemId
                        return assignment ? assignedBy ?? sender : sender
                    }, toolRow: toolRow)
                    ForEach(Array(runtime.shownRequests.enumerated()), id: \.element.requestId) { index, record in
                        RequestCard(record: record, session: session, worktreePath: worktreePath)
                            .environment(\.isPrimaryRequest, index == 0)
                    }
                    if let pause = session.pause {
                        PausedCard(session: session, pause: pause).font(.body)
                    }
                    if let login = session.loginRequest, session.waitsForLogin, !runtime.turnActive {
                        LoginCard(session: session, request: login).font(.body)
                    }
                    if session.status == .failed, !runtime.turnActive {
                        ErrorCard(session: session, openTerminal: openTerminal)
                    }
                    if runtime.turnActive && runtime.pending.isEmpty {
                        BusyRow(since: runtime.turnStartedAt)
                    } else if !runtime.turnActive && !runtime.backgroundTasks.isEmpty {
                        BackgroundRow(tasks: runtime.backgroundTasks)
                    }
                    ForEach(runtime.queued) { queued in
                        let sent = MessageSender.split(queued.message.text)
                        UserMessageRow(text: sent.body, images: queued.message.images, sender: sent.sender,
                                       waiting: .nextStep(queued, sessionId: session.id ?? -1, onWithdrawn: onWithdrawn))
                    }
                    ForEach(Array(runtime.outbox.enumerated()), id: \.offset) { _, message in
                        let sent = MessageSender.split(message.text)
                        UserMessageRow(text: sent.body, images: message.images, sender: sent.sender, waiting: .afterTurn)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .font(.system(.callout, design: .monospaced))
                .lineSpacing(3)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opensFiles(in: worktreePath, turnActive: runtime.turnActive)
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: runtime.conversation.items.count) { scroll(proxy) }
            .onChange(of: runtime.turnActive) { scroll(proxy) }
            .onChange(of: runtime.pending.count) { scroll(proxy) }
            .onChange(of: runtime.queued.count) { scroll(proxy) }
            .onChange(of: session.waitsForLogin) { scroll(proxy) }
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
}

/// The rows of a conversation, for an agent and for a subagent: messages, text, steps and notices, with quiet steps
/// folded. Goes in a lazy stack.
struct ConversationRows: View {
    var items: [ConversationItem]
    /// Paths in tool calls are shown relative to this folder.
    var worktreePath: String
    /// Who sent a message, given the sender its text names.
    var sender: (ConversationItem, MessageSender) -> MessageSender = { $1 }
    /// A view of its own for a tool call; nil = the usual row.
    var toolRow: ((ToolCall) -> AnyView?)?

    var body: some View {
        ForEach(ConversationLayout.blocks(items)) { block in
            switch block {
            case .item(let item):
                row(item).id(block.id)
            case .folded(let calls, _):
                FoldedSteps(calls: calls, worktreePath: worktreePath).id(block.id)
            case .tasks(let list, let calls, _):
                TaskListStep(items: list, calls: calls, worktreePath: worktreePath).id(block.id)
            }
        }
    }

    @ViewBuilder private func row(_ item: ConversationItem) -> some View {
        switch item.kind {
        case .user(let text, let images):
            // The sender is in the text: a main agent's message and Kestrel's own start with a line that says so.
            let sent = MessageSender.split(text)
            UserMessageRow(text: sent.body, images: images, sender: sender(item, sent.sender))
        case .assistant(let text):
            Bullet(color: .primary) { MarkdownText(text: text) }
        case .thinking(let text):
            ThinkingRow(text: text)
        case .tool(let call) where call.name == "AskUserQuestion" && call.isFinished:
            Bullet(color: .signalGreen) { AnsweredQuestionsRow(call: call) }
        case .tool(let call) where call.name == "ExitPlanMode":
            Bullet(color: .signalBlue) { PlanRow(call: call) }
        case .tool(let call):
            if let custom = toolRow?(call) {
                custom
            } else {
                ToolCallRow(call: call, worktreePath: worktreePath)
            }
        case .notice(let notice):
            NoticeRow(notice: notice)
        }
    }
}

/// "⏺" before Claude's text and steps.
private struct Bullet<Content: View>: View {
    var color: Color
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "⏺").foregroundStyle(color)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "> …": what was sent, on a grey band. A message of the main agent, the project chat or
/// Kestrel itself says whose it is.
private struct UserMessageRow: View {
    var text: String
    var images: [PromptImage] = []
    /// You, the agent's main agent, the project chat, or Kestrel itself.
    var sender: MessageSender = .you
    /// The message is not with Claude yet.
    var waiting: Waiting?

    enum Waiting {
        /// It waits in Kestrel until the turn is over.
        case afterTurn
        /// It waits at the CLI, which takes it in at Claude's next step (Besluiten, *Berichten tijdens een beurt*).
        case nextStep(QueuedMessage, sessionId: Int64, onWithdrawn: (UserMessage) -> Void)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if sender != .you {
                Text(sender.displayName)
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(senderColor)
            }
            if !images.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(images) { image in
                        PromptImageThumbnail(image: image, size: 96)
                    }
                }
                .padding(.bottom, text.isEmpty ? 0 : 4)
            }
            if !text.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: ">").foregroundStyle(.secondary)
                    FileLinkedText(text: text, prose: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            switch waiting {
            case .afterTurn?:
                Label("Wordt verstuurd zodra de beurt klaar is", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            case .nextStep(let queued, let sessionId, let onWithdrawn)?:
                QueuedMessageLine(queued: queued, sessionId: sessionId, mayWithdraw: sender == .you, onWithdrawn: onWithdrawn)
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .opacity(waiting == nil ? 1 : 0.75)
        .padding(.top, 4)
    }

    private var senderColor: Color {
        switch sender {
        case .you: .secondary
        case .mainAgent: .signalPurple
        case .kestrel: .signalBlue
        case .handoff, .projectChat: .signalGreen
        }
    }
}

/// The indent of what goes under a step's name: the width of "⏺" and the space after it.
private let stepIndent: CGFloat = 20

/// "⏺ 2 bestanden gelezen, 1 keer gezocht  tonen"; a click shows the steps.
private struct FoldedSteps: View {
    var calls: [ToolCall]
    var worktreePath: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "⏺")
                    Text(verbatim: ConversationLayout.summary(calls))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(expanded ? "verbergen" : "tonen").foregroundStyle(Color.accentColor)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ConversationLayout.names(calls))
            if expanded {
                ForEach(calls, id: \.id) { call in
                    ToolCallRow(call: call, worktreePath: worktreePath)
                }
                .padding(.leading, stepIndent)
            }
        }
    }
}

/// "⏺ Update Todos" with Claude's task list as these steps left it: ☒ done, ☐ still to do.
private struct TaskListStep: View {
    var items: [TaskList.Item]
    var calls: [ToolCall]
    var worktreePath: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                expanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "⏺").foregroundStyle(Color.signalGreen)
                    Text(verbatim: "Update Todos").fontWeight(.semibold)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ConversationLayout.names(calls))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "⎿").foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        let done = item.status == .completed
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: done ? "☒" : "☐").foregroundStyle(done ? Color.signalGreen : Color.primary)
                            Text(item.subject)
                                .strikethrough(done)
                                .fontWeight(item.status == .inProgress ? .semibold : .regular)
                                .foregroundStyle(done ? Color.secondary : Color.primary)
                        }
                    }
                }
                .textSelection(.enabled)
            }
            .padding(.leading, stepIndent)
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(calls, id: \.id) { call in
                        ToolCallRow(call: call, worktreePath: worktreePath)
                    }
                }
                .padding(.leading, stepIndent)
                .padding(.top, 4)
            }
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
            Text("✻ Denkt na")
                .foregroundStyle(.secondary)
        }
    }
}

/// One step as the CLI shows it: "⏺ Update(src/a.ts)", under it "⎿ 3 regels erbij, 1 eraf" and the change with
/// line numbers, or the first lines a command printed. A click on the name shows its input and whole result.
struct ToolCallRow: View {
    var call: ToolCall
    var worktreePath: String
    @State private var expanded = false

    @Environment(\.fileLinks) private var fileLinks

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let file = call.filePath.flatMap({ fileLinks?.finder.file($0) }) {
                // "Update(src/a.ts)": the file opens, the rest of the row shows the step.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    toggle { name("(") }
                    Text(link(to: file))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(call.summary)
                    toggle {
                        Text(verbatim: ")")
                        rest
                    }
                    .accessibilityHidden(true)
                }
            } else {
                toggle {
                    name(arguments.isEmpty ? "" : "(\(arguments))")
                    rest
                }
            }
            if let output = call.output {
                StepOutputView(output: output, images: call.images).padding(.leading, stepIndent)
            } else if !call.isFinished {
                HStack(spacing: 8) {
                    Text(verbatim: "⎿").foregroundStyle(.tertiary)
                    Text("loopt…").foregroundStyle(.secondary)
                }
                .padding(.leading, stepIndent)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    CodeBox(text: inputText, caption: String(localized: "Invoer"))
                    if let result = call.result {
                        CodeBox(text: Self.clip(result), caption: call.isError ? String(localized: "Fout") : String(localized: "Resultaat"), isError: call.isError)
                    }
                }
                .padding(.leading, stepIndent)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var bullet: some View {
        if !call.isFinished {
            ProgressView().controlSize(.mini).frame(width: 12)
        } else {
            Text(verbatim: "⏺").foregroundStyle(call.isError ? Color.signalRed : call.name == "Agent" || call.name == "Task" ? Color.signalPurple : Color.signalGreen)
        }
    }

    private var arguments: String { call.arguments(relativeTo: worktreePath) }

    private func link(to file: FileLink) -> AttributedString {
        var text = AttributedString(arguments)
        text.link = file.address
        text.foregroundColor = .accentColor
        return text
    }

    private func toggle(@ViewBuilder label: () -> some View) -> some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) { label() }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(call.name == call.displayName ? call.summary : "\(call.name): \(call.summary)")
    }

    @ViewBuilder private func name(_ arguments: String) -> some View {
        bullet
        (Text(verbatim: call.displayName).fontWeight(.semibold) + Text(verbatim: arguments))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder private var rest: some View {
        Spacer(minLength: 8)
        if let duration = call.duration, duration >= 10 {
            Text(Format.seconds(duration)).font(.caption).foregroundStyle(.tertiary)
        }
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

/// What a step gave, after "⎿": a line about it, the first lines it printed or wrote, and the change of an edit.
/// "… nog 6 regels" shows the rest.
private struct StepOutputView: View {
    var output: StepOutput
    /// What it showed, such as a screenshot of the browser.
    var images: [PromptImage] = []
    @State private var showAll = false

    /// Lines of output, and of a change, shown before "… nog N regels".
    static let outputPreview = 4
    static let changePreview = 40

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "⎿").foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 4) {
                if let summary = output.summary {
                    Text(summary).foregroundStyle(output.isError ? Color.signalRed : Color.secondary)
                }
                if !output.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(shownLines.enumerated()), id: \.offset) { _, line in
                            FileLinkedText(text: line.isEmpty ? " " : line.replacingOccurrences(of: "\t", with: "    "))
                                .lineLimit(showAll ? nil : 1)
                                .truncationMode(.tail)
                                .foregroundStyle(output.isError ? Color.signalRed : Color.secondary)
                        }
                    }
                }
                if !output.hunks.isEmpty {
                    StepDiff(hunks: output.hunks, limit: showAll ? nil : Self.changePreview)
                        .padding(.top, 2)
                }
                if !images.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(images) { PromptImageThumbnail(image: $0, size: 120, keepsShape: true) }
                    }
                    .padding(.vertical, 2)
                }
                if hiddenLines > 0 {
                    if showAll {
                        // Kept out of memory: the details of the step have the whole result.
                        Text("… nog \(hiddenLines) regels").foregroundStyle(.tertiary)
                    } else {
                        Button("… nog \(hiddenLines) regels") { showAll = true }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var shownLines: [String] { showAll ? output.lines : Array(output.lines.prefix(Self.outputPreview)) }

    private var changeLines: Int { output.hunks.reduce(0) { $0 + $1.lines.count } }

    private var hiddenLines: Int {
        if showAll { return output.omitted }
        let lines = max(0, output.lines.count - Self.outputPreview) + output.omitted
        return lines + max(0, changeLines - Self.changePreview)
    }
}

/// The change of an edit as the CLI shows it: line number, sign and code, taken out on red and put in on green,
/// "⋮" between the pieces.
private struct StepDiff: View {
    var hunks: [DiffHunk]
    /// At most this many lines; nil = all.
    var limit: Int?

    private enum Row {
        case gap
        case line(DiffLine)
    }

    var body: some View {
        let width = numberWidth
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .gap:
                    Text(verbatim: "⋮")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                case .line(let line):
                    lineRow(line, width: width)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.15)))
    }

    private func lineRow(_ line: DiffLine, width: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if width > 0 {
                let number = line.number.map(String.init) ?? ""
                Text(verbatim: String(repeating: " ", count: max(0, width - number.count)) + number)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 8)
            }
            Text(verbatim: line.kind == .removed ? "-" : line.kind == .added ? "+" : " ")
                .foregroundStyle(line.kind == .removed ? Color.signalRed : Color.signalGreen)
                .frame(width: 14, alignment: .leading)
            Text(verbatim: line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(line.kind))
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color.signalGreen.opacity(0.12)
        case .removed: Color.signalRed.opacity(0.12)
        default: .clear
        }
    }

    /// Digits of the largest line number; 0 when the change has none (an edit without a patch).
    private var numberWidth: Int {
        hunks.flatMap(\.lines).compactMap(\.number).max().map { String($0).count } ?? 0
    }

    private var rows: [Row] {
        var rows: [Row] = []
        var count = 0
        for (index, hunk) in hunks.enumerated() {
            if index > 0 { rows.append(.gap) }
            for line in hunk.lines {
                if let limit, count >= limit { return rows }
                rows.append(.line(line))
                count += 1
            }
        }
        return rows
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
    /// In a markdown file: which text this is, for the hits of a search.
    var number = 0
    /// Long lines go on below instead of out of sight, for what the user has to read before saying yes.
    var wraps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let caption {
                Text(caption).font(.caption).foregroundStyle(isError ? .signalRed : .secondary)
            }
            Group {
                if wraps { content } else { HitScrollView { content } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            // In the conversation the background is the same.
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        }
    }

    private var content: some View {
        SearchedText(string: AttributedString(text.isEmpty ? String(localized: "(leeg)") : text), number: number)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: !wraps, vertical: wraps)
            .padding(8)
    }
}

private struct NoticeRow: View {
    var notice: ConversationItem.Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "⎯").foregroundStyle(.tertiary)
            Text(text)
                .foregroundStyle(color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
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
        case .compacted(let compaction):
            Self.text(compaction)
        }
    }

    /// "Context samengevat: 21k → 6k tokens"; when Claude Code did it by itself, that it was full.
    private static func text(_ compaction: Compaction) -> String {
        let auto = compaction.trigger == "auto"
        guard let before = compaction.before, let after = compaction.after else {
            return auto ? String(localized: "De context was vol; Claude Code vatte het gesprek samen.")
                : String(localized: "Context samengevat.")
        }
        let (from, to) = (Format.tokens(before), Format.tokens(after))
        return auto ? String(localized: "De context was vol; Claude Code vatte het gesprek samen: \(from) → \(to) tokens.")
            : String(localized: "Context samengevat: \(from) → \(to) tokens.")
    }

    private var color: Color {
        switch notice {
        case .error: .signalRed
        case .blocked: .signalOrange
        default: .secondary
        }
    }
}

/// "✻ Bezig… (0:41 · ⌘. onderbreekt)", ticking; without the shortcut for a subagent, which has its own *Stop*.
struct BusyRow: View {
    var since: Date?
    var interruptible = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                Text(verbatim: "✻")
                if let since, !interruptible {
                    Text("Bezig… (\(Self.clock(context.date.timeIntervalSince(since))))").monospacedDigit()
                } else if let since {
                    Text("Bezig… (\(Self.clock(context.date.timeIntervalSince(since))) · ⌘. onderbreekt)")
                        .monospacedDigit()
                } else {
                    Text("Bezig…")
                }
            }
            .foregroundStyle(Color.signalOrange)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Under a message that waits at the CLI: Claude reads it at its next step, unless you send it now or take it back
/// (Besluiten, *Berichten tijdens een beurt*). Only your own message goes back to your input field.
private struct QueuedMessageLine: View {
    var queued: QueuedMessage
    var sessionId: Int64
    var mayWithdraw: Bool
    var onWithdrawn: (UserMessage) -> Void

    @Environment(AppModel.self) private var model

    /// The subagents and commands the turn waits for; *Nu sturen* moves them to the background.
    private var waitsFor: [SubagentNode] { model.sessions?.runtime(sessionId)?.foregroundTasks ?? [] }

    private var when: Text {
        let tasks = waitsFor
        guard let only = tasks.first else { return Text("Claude leest dit bij de volgende stap") }
        guard tasks.count == 1 else { return Text("Claude leest dit als het lopende werk klaar is") }
        return only.kind == .agent ? Text("Claude leest dit als de hulpagent klaar is")
            : Text("Claude leest dit als het commando klaar is")
    }

    var body: some View {
        HStack(spacing: 8) {
            Label { when } icon: { Image(systemName: "text.bubble") }
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if queued.isHandled {
                ProgressView().controlSize(.mini)
            }
            Button("Nu sturen") { model.sessions?.sendNow(queued.id, in: sessionId) }
                .help(waitsFor.isEmpty ? Text("Onderbreekt wat Claude doet, zodat hij dit bericht meteen leest")
                    : Text("Zet wat Claude afwacht op de achtergrond, zodat hij dit bericht meteen leest. Het werk loopt door."))
            if mayWithdraw {
                Button("Intrekken", action: withdraw)
                    .help("Haalt het bericht terug naar het invoerveld, voordat Claude het leest")
            }
        }
        .font(.caption)
        .controlSize(.small)
        .disabled(queued.isHandled)
    }

    private func withdraw() {
        Task {
            if let message = await model.sessions?.withdraw(queued.id, from: sessionId) { onWithdrawn(message) }
        }
    }
}

/// Subagents and commands that still run after the turn; Claude continues by itself when they are done.
private struct BackgroundRow: View {
    var tasks: [BackgroundTaskInfo]

    private var names: [String] { tasks.compactMap { $0.description ?? $0.subagentType } }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if tasks.count == 1, tasks[0].isAgent {
                Text("1 agent werkt op de achtergrond…")
            } else if tasks.count == 1 {
                Text("1 taak loopt op de achtergrond…")
            } else if tasks.allSatisfy(\.isAgent) {
                Text("\(tasks.count) agents werken op de achtergrond…")
            } else {
                Text("\(tasks.count) taken lopen op de achtergrond…")
            }
            if !names.isEmpty {
                Text(names.joined(separator: ", "))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// An agent that stopped with an error: the error, *Opnieuw proberen* and *Open de terminal*.
private struct ErrorCard: View {
    var session: Session
    var openTerminal: () -> Void

    @Environment(AppModel.self) private var model

    private var lines: [String] {
        (session.lastError ?? "").split(whereSeparator: \.isNewline).map(String.init)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lines.first ?? String(localized: "De agent stopte met een fout."))
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.signalRed)
                .textSelection(.enabled)
            Text(lines.count > 1 ? lines.dropFirst().joined(separator: "\n")
                 : String(localized: "Los het op als het iets voor jou is, en kies dan Opnieuw proberen. De worktree en zijn wijzigingen blijven bewaard."))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            FlowLayout(spacing: 8) {
                Button("Opnieuw proberen") { retry() }
                    .buttonStyle(.borderedProminent)
                    .tint(.signalRed)
                Button("Open de terminal", action: openTerminal)
                if isLoginProblem {
                    Button("Claude Code koppelen…") { model.showClaudeSetup = true }
                }
            }
        }
        .font(.body)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.signalRed.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.signalRed.opacity(0.35)))
        .padding(.top, 4)
    }

    /// A message that it may try again; the session resumes with it.
    private func retry() {
        guard let id = session.id else { return }
        model.sessions?.send(UserMessage(text: String(localized: "Probeer het opnieuw: ga verder waar je gebleven was.")), to: id)
        model.updateKeepAwake()
    }

    private var isLoginProblem: Bool {
        let lower = (session.lastError ?? "").lowercased()
        return lower.contains("login") || lower.contains("logged in") || lower.contains("niet gevonden")
            || lower.contains("not found") || lower.contains("api key")
    }
}
