import SwiftUI
import KestrelCore

/// The focus of a subagent or background command (PLAN fase 8): what it was asked, what it
/// reported, its output, *Stop deze subagent*, and a message that goes to its main agent.
struct SubagentFocusView: View {
    var sessionId: Int64
    var taskId: String
    var workspace: Workspace

    @Environment(AppModel.self) private var model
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
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(node)
                    if waiting {
                        Banner(style: .warning, text: "Deze subagent wacht op jou. De vraag staat bij de hoofdagent.") {
                            Button("Toon vraag") { model.selection = .session(sessionId) }
                        }
                    }
                    if let prompt = node.prompt, !prompt.isEmpty {
                        TextBlock(label: briefLabel(node), text: prompt)
                    }
                    if let report = node.report, !report.isEmpty {
                        TextBlock(label: reportLabel(node), text: report, tint: .signalGreen)
                    }
                    outputPanel(node)
                    if node.kind == .agent && node.isRunning {
                        messageField
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: 820, alignment: .leading)
            }
            .task(id: "\(taskId)-\(node.status.rawValue)") { await refresh(running: node.isRunning) }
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
                    Button(node.kind == .agent ? "Stop deze subagent" : "Stoppen", role: .destructive) {
                        manager?.stopSubagent(sessionId, taskId: taskId)
                    }
                    .foregroundStyle(.signalRed)
                    .disabled(node.stopRequested || manager?.runtime(sessionId)?.hasProcess != true)
                    .help(node.kind == .agent
                          ? "Stopt deze subagent en wat hij startte; de hoofdagent en de rest gaan door"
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
        if let model = node.modelChoice { parts.append(model.displayName) } else if let model = node.model { parts.append(model) }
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
        if node.kind == .command { return String(localized: "Commando") }
        if let parent = parentName(node) { return String(localized: "Opdracht van \(parent)") }
        return String(localized: "Opdracht van de hoofdagent")
    }

    private func reportLabel(_ node: SubagentNode) -> String {
        if let parent = parentName(node) { return String(localized: "Verslag aan \(parent)") }
        return String(localized: "Verslag aan de hoofdagent")
    }

    // MARK: Output

    private func outputPanel(_ node: SubagentNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Uitvoer").fontWeight(.semibold)
                Text(liveText(node)).foregroundStyle(.secondary)
                Spacer()
                Text(node.kind == .agent ? String(localized: "alleen kijken") : String(localized: "proces op de achtergrond"))
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if node.kind == .command && output.count > Self.linesWithoutScrolling {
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
        if node.kind == .command {
            guard node.isRunning else { return String(localized: "Geen uitvoer bewaard.") }
            return node.outputFile == nil ? String(localized: "De uitvoer verschijnt hier als het commando klaar is.")
                : String(localized: "Nog geen uitvoer.")
        }
        return node.isRunning ? String(localized: "Nog niets te zien.") : String(localized: "Het transcript van deze subagent is niet (meer) te vinden.")
    }

    /// Reads the output; while the agent runs, again every two seconds.
    private func refresh(running: Bool) async {
        repeat {
            if let lines = manager?.output(of: taskId, in: sessionId), lines != output { output = lines }
            guard running else { return }
            try? await Task.sleep(for: .seconds(2))
        } while !Task.isCancelled
    }

    // MARK: Message

    private var messageField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Een subagent spreek je niet direct aan. Je bericht gaat naar de hoofdagent van \(mainName).")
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

private struct OutputLineView: View {
    var line: OutputLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(marker)
                .foregroundStyle(line.kind == .tool ? Color.signalGreen : .secondary)
                .frame(width: 12, alignment: .leading)
            Text(line.text)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var marker: String {
        switch line.kind {
        case .tool: "●"
        case .result, .error: "⎿"
        case .text: ""
        }
    }

    private var color: Color {
        switch line.kind {
        case .tool, .text: .primary
        case .result: .secondary
        case .error: .signalRed
        }
    }
}

