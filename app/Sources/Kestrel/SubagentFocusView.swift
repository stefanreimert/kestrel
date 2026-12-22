import SwiftUI
import KestrelCore

/// The focus of a subagent or background command, with *Stop deze subagent*. A subagent: what it was
/// asked, what it did as in the *Claude* tab, its report, and a message that goes to its main agent (Besluiten,
/// *Hulpagent van dichtbij*). A command: its output.
struct SubagentFocusView: View {
    var sessionId: Int64
    var taskId: String
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    /// What a subagent did; nil until its transcript has been read.
    @State private var shown: SubagentConversation?
    @State private var end = EndInView()
    /// What a command printed.
    @State private var output: [OutputLine] = []
    @State private var draft = ""

    private var manager: SessionManager? { model.sessions }
    private var tree: AgentTree { manager?.agentTree(sessionId) ?? AgentTree() }
    private var node: SubagentNode? { tree.node(taskId) }
    private var feature: AgentNode? { workspace.node(sessionId: sessionId) }
    /// The feature or subtask whose main agent this belongs to.
    private var mainName: String { feature?.title ?? model.session(id: sessionId)?.title ?? "" }

    private var waiting: Bool {
        manager?.openRequests.contains { $0.sessionId == sessionId && $0.agentId == taskId } == true
    }

    var body: some View {
        if let node {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    header(node)
                    if waiting {
                        Banner(style: .warning, text: "Deze hulpagent wacht op jou. De vraag staat bij de hoofdagent.") {
                            Button("Toon vraag") { model.selection = .session(sessionId) }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
                Divider()
                if node.kind == .command {
                    commandBody(node)
                } else {
                    conversation(node)
                    if node.isRunning {
                        messageField
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                }
            }
            .task(id: ReadKey(status: node.status, report: node.report)) { await refresh(node) }
        } else {
            ContentUnavailableView("Niet meer te vinden", systemImage: "questionmark.folder",
                                   description: Text("Kies links iets anders."))
        }
    }

    // MARK: Header

    private func header(_ node: SubagentNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Crumb(parts: crumb(node))
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(node.title).font(.title2.weight(.semibold))
                        if !node.subject.isEmpty {
                            Text(node.subject).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    HStack(spacing: 8) {
                        StateChip(state: node.state(waiting: waiting))
                        Text(meta(node))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                if node.isRunning {
                    Button(node.kind == .agent ? "Stop deze hulpagent" : "Stoppen", role: .destructive) {
                        manager?.stopSubagent(sessionId, taskId: taskId)
                    }
                    .foregroundStyle(.signalRed)
                    .disabled(node.stopRequested || manager?.runtime(sessionId)?.hasProcess != true)
                    .help(node.kind == .agent
                          ? "Stopt deze hulpagent en wat hij startte; de hoofdagent en de rest gaan door"
                          : "Stopt dit commando; de agents gaan door")
                }
                Button("Naar de hoofdagent") { model.selection = .session(sessionId) }
            }
        }
    }

    /// "Bus › Inloggen › general-purpose › Explore".
    private func crumb(_ node: SubagentNode) -> [String] {
        var trail: [String] = []
        var parent = node.parentId.flatMap { tree.node($0) }
        while let current = parent {
            trail.insert(current.title, at: 0)
            parent = current.parentId.flatMap { tree.node($0) }
        }
        let project = feature.flatMap { workspace.project($0.projectId)?.project.name }
        let repo = feature.flatMap { workspace.repoToShow($0.repoId, projectId: $0.projectId)?.name }
        return [project, repo, mainName].compactMap { $0 } + trail + [node.title]
    }

    /// "subagent · Haiku 5.5 · 14k tokens · 6 tools".
    private func meta(_ node: SubagentNode) -> String {
        var parts = [node.role]
        if let model = ModelChoice.versionedName(cliModel: node.model) ?? node.model { parts.append(model) }
        if node.isBackground && node.kind == .agent { parts.append(String(localized: "op de achtergrond")) }
        if node.usage.total > 0 { parts.append(String(localized: "\(Format.tokens(node.usage.total)) tokens")) }
        if node.toolUses > 0 { parts.append(node.toolUses == 1 ? String(localized: "1 tool") : String(localized: "\(node.toolUses) tools")) }
        if node.stopRequested { parts.append(String(localized: "stopt…")) }
        return parts.joined(separator: " · ")
    }

    private func parentName(_ node: SubagentNode) -> String? {
        node.parentId.flatMap { tree.node($0) }?.title
    }

    private func briefLabel(_ node: SubagentNode) -> String {
        if let parent = parentName(node) { return String(localized: "Opdracht van \(parent)") }
        return String(localized: "Opdracht van de hoofdagent")
    }

    private func reportLabel(_ node: SubagentNode) -> String {
        if let parent = parentName(node) { return String(localized: "Verslag aan \(parent)") }
        return String(localized: "Verslag aan de hoofdagent")
    }

    /// Green is for work that is done; what a failed or stopped one left is no such report.
    private func reportTint(_ node: SubagentNode) -> Color {
        switch node.status {
        case .running, .done: .signalGreen
        case .failed: .signalRed
        case .stopped: .secondary
        }
    }

    // MARK: A subagent's conversation

    private var worktreePath: String {
        guard let id = model.session(id: sessionId)?.worktreeId else { return "" }
        return model.worktree(id: id)?.path ?? ""
    }

    private func conversation(_ node: SubagentNode) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let prompt = node.prompt, !prompt.isEmpty {
                        BriefBlock(label: briefLabel(node), text: prompt)
                    }
                    if let shown {
                        if !shown.hasTranscript && !node.isRunning {
                            Text("Het transcript van deze hulpagent is niet (meer) te vinden.").foregroundStyle(.secondary)
                        }
                        // Whoever writes to a subagent is the agent that started it, not you.
                        ConversationRows(items: shown.conversation.items, worktreePath: worktreePath,
                                         sender: { _, _ in .mainAgent(nil) })
                        if let report = shown.report {
                            ReportBlock(label: reportLabel(node), text: report, tint: reportTint(node))
                        }
                    }
                    if node.isRunning && !waiting {
                        BusyRow(since: node.startedAt, interruptible: false)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .onGeometryChange(for: Bool.self) { marker in
                            guard let view = marker.bounds(of: .scrollView) else { return true }
                            return marker.frame(in: .scrollView).maxY <= view.height + 24
                        } action: { end.isVisible = $0 }
                        // Far from the end the lazy stack drops it.
                        .onDisappear { end.isVisible = false }
                }
                .font(.system(.callout, design: .monospaced))
                .lineSpacing(3)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opensFiles(in: worktreePath, turnActive: node.isRunning)
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: shown) { old, _ in
                if old == nil || end.isVisible { scroll(proxy, animated: old != nil) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        withAnimation(animated ? .easeOut(duration: 0.15) : nil) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    // MARK: A command's output

    private func commandBody(_ node: SubagentNode) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let prompt = node.prompt, !prompt.isEmpty {
                    TextBlock(label: String(localized: "Commando"), text: prompt)
                }
                if let report = node.report, !report.isEmpty {
                    TextBlock(label: reportLabel(node), text: report, tint: reportTint(node))
                }
                outputPanel(node)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func outputPanel(_ node: SubagentNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Uitvoer").fontWeight(.semibold)
                Text(liveText(node)).foregroundStyle(.secondary)
                Spacer()
                Text("proces op de achtergrond").foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if output.count > Self.linesWithoutScrolling {
                // A long command: its own box that stays at the newest line while it runs.
                ScrollView {
                    outputLines(node)
                }
                .frame(height: 400)
                .defaultScrollAnchor(.bottom)
            } else {
                outputLines(node)
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    /// More lines than this and a command's output scrolls in a box of its own.
    private static let linesWithoutScrolling = 25

    private func outputLines(_ node: SubagentNode) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if output.isEmpty {
                Text(emptyText(node)).foregroundStyle(.secondary)
            } else {
                ForEach(output) { line in
                    OutputLineView(line: line)
                }
            }
        }
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    private func liveText(_ node: SubagentNode) -> String {
        switch node.status {
        case .running: node.stopRequested ? String(localized: "stopt…") : String(localized: "live")
        case .done: String(localized: "afgelopen")
        case .stopped: String(localized: "gestopt")
        case .failed: String(localized: "fout")
        }
    }

    private func emptyText(_ node: SubagentNode) -> String {
        guard node.isRunning else { return String(localized: "Geen uitvoer bewaard.") }
        return node.outputFile == nil ? String(localized: "De uitvoer verschijnt hier als het commando klaar is.")
            : String(localized: "Nog geen uitvoer.")
    }

    // MARK: Reading

    /// What changes how the transcript reads: a new status, or the report that follows it.
    private struct ReadKey: Equatable {
        var status: SubagentNode.Status
        var report: String?
    }

    /// Reads the transcript or the output: every two seconds while it runs, and once more after it ended, for the
    /// last lines the CLI still had to write.
    private func refresh(_ node: SubagentNode) async {
        var size: Int?
        for turn in 0... {
            if node.kind == .command {
                if let lines = manager?.commandOutput(of: taskId, in: sessionId), lines != output { output = lines }
            } else if let url = manager?.subagentTranscriptURL(of: taskId, in: sessionId) {
                // Only lines are added to a transcript: the same size means nothing new.
                let now = TranscriptReader.size(of: url)
                if size == nil || now != size {
                    size = now
                    // A long transcript takes a while to read; the window stays responsive.
                    let read = await Task.detached { SubagentConversation.read(url, of: node) }.value
                    guard !Task.isCancelled else { return }
                    if read != shown { shown = read }
                }
            } else if shown == nil {
                shown = SubagentConversation([], of: node)
            }
            guard node.isRunning || turn == 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
        }
    }

    // MARK: Message

    private var messageField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Een hulpagent spreek je niet direct aan. Je bericht gaat naar de hoofdagent van \(mainName).")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 8) {
                PromptTextView(text: $draft, acceptsImages: false, submitsOnReturn: true, maxLines: 6, onSubmit: send)
                    .padding(.horizontal, -5)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("Bericht aan de hoofdagent van \(mainName)…")
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                Button("Stuur", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        manager?.send(UserMessage(text: text), to: sessionId, about: taskId, delivery: .duringTurn)
        draft = ""
    }
}

/// A labelled block of text: *Opdracht van …* or, green, *Verslag aan …*.
private struct TextBlock: View {
    var label: String
    var text: String
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint ?? .secondary)
            Text(text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((tint ?? .clear).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((tint ?? Color(nsColor: .separatorColor)).opacity(tint == nil ? 1 : 0.4)))
    }
}

/// Whether the end of the conversation is in view: then it follows what comes in, and else you are reading back. A
/// class, as a change must not redraw the pane: that would cut off the scrolling that caused it.
@MainActor private final class EndInView {
    var isVisible = true
}

/// *Opdracht van …*: its first lines, as instructions are often long; *tonen* shows the rest.
private struct BriefBlock: View {
    var label: String
    var text: String
    @State private var expanded = false

    private static let previewLines = 3

    /// Whether the preview leaves something out; a long line wraps, so length counts too.
    private var isLong: Bool { text.count > 240 || text.split(separator: "\n", omittingEmptySubsequences: false).count > Self.previewLines }

    /// Without empty lines, so the few lines of the preview say something.
    private var preview: String {
        text.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if isLong {
                    Button(expanded ? "verbergen" : "tonen") { expanded.toggle() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            FileLinkedText(text: expanded || !isLong ? text : preview, prose: true)
                .lineLimit(expanded || !isLong ? nil : Self.previewLines)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// *Verslag aan …*, in green when the subagent finished: what it handed over, with its markdown.
private struct ReportBlock: View {
    var label: String
    var text: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(tint)
            MarkdownText(text: text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.4)))
    }
}

private struct OutputLineView: View {
    var line: OutputLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "⎿").frame(width: 12, alignment: .leading)
            Text(line.text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
    }
}
