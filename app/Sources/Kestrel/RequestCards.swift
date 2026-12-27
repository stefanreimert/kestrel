import SwiftUI
import KestrelCore

/// What Claude waits on, at the end of the conversation: a permission request, a question or a plan.
struct RequestCard: View {
    var record: PendingRequest
    var session: Session
    var worktreePath: String

    var body: some View {
        switch record.kind {
        case .tool:
            if let connection = record.connection {
                ReadConnectionCard(record: record, name: Connection.displayName(connection))
            } else {
                ApprovalCard(record: record, session: session, worktreePath: worktreePath)
            }
        case .question:
            if let question = record.request.serverQuestion {
                ServerQuestionCard(record: record, question: question)
            } else {
                QuestionCard(record: record)
            }
        case .plan: PlanCard(record: record, session: session)
        }
    }
}

/// The frame all cards share: tinted, with a dot and a heading.
struct RequestFrame<Content: View>: View {
    var title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    var tint: Color = .signalOrange
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                (Text(title).fontWeight(.semibold) + (subtitle.map { Text(verbatim: " ") + Text($0) } ?? Text(verbatim: "")).foregroundStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .font(.body)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.35)))
        .padding(.top, 4)
    }
}

/// "⌘↩" next to a button title, on the card that has the shortcut.
struct ShortcutLabel: View {
    var title: LocalizedStringKey
    @Environment(\.isPrimaryRequest) private var isPrimary

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if isPrimary { Text(verbatim: "⌘↩").opacity(0.7) }
        }
    }
}

extension KeyboardShortcut {
    /// ⌘↩ answers the first waiting request with its main button.
    static let approve = KeyboardShortcut(.return, modifiers: .command)
}

private struct PrimaryRequestKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Only the first waiting card gets ⌘↩.
    var isPrimaryRequest: Bool {
        get { self[PrimaryRequestKey.self] }
        set { self[PrimaryRequestKey.self] = newValue }
    }
}

// MARK: - Reading from a connection

/// The project chat wants to read from a connection for the first time (Besluiten, *Projectchat leest GitHub en
/// koppelingen*): one answer for the project, for every tool there that only reads. What changes something has its own
/// card, per action.
private struct ReadConnectionCard: View {
    var record: PendingRequest
    var name: String

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model

    var body: some View {
        RequestFrame(title: "Mag de projectchat \(name) lezen?") {
            Text("Je kiest één keer voor dit project. Het geldt voor wat \(name) zelf als lezen aanmerkt; wil hij iets veranderen, versturen of in een bestand opslaan, dan vraagt hij dat apart. Intrekken doe je in het project-overzicht.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CodeBox(text: call, wraps: true)
            FlowLayout(spacing: 8) {
                Button { model.allowReading(record) } label: { ShortcutLabel(title: "Toestaan voor dit project") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(isPrimary ? .approve : nil)
                Button("Niet nu") { model.refuseReading(record) }
                    .help("Claude gaat verder zonder \(name); de volgende keer vraagt hij het opnieuw")
            }
        }
    }

    /// What it wants to look up now: the tool and what it asks.
    private var call: String {
        let request = record.request
        let tool = request.connectionTool ?? request.toolName
        return request.input.object?.isEmpty == false ? tool + "\n" + request.input.prettyText : tool
    }
}

// MARK: - Permission

private struct ApprovalCard: View {
    var record: PendingRequest
    var session: Session
    var worktreePath: String

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var denying = false
    @State private var reason = ""

    private var request: PermissionRequest { record.request }
    private var rules: [String] { request.suggestedRules }
    private var safety: CommandSafety { model.sessions?.safety(of: record) ?? .unsafe(SafeCommandClassifier.unknown) }
    /// The subagent that asks; nil when the main agent does.
    private var subagent: String? {
        guard let agentId = record.agentId else { return nil }
        // Its task, as in the tree: with three at work "Explore" does not say which one asks.
        return model.sessions?.agentTree(record.sessionId).node(agentId).map { "“\($0.label)”" } ?? "agent"
    }

    var body: some View {
        RequestFrame(title: request.isClassifierBlock ? "Auto mode vraagt het je" : "Toestemming nodig",
                     subtitle: subagent.map { "· hulpagent \($0) \(request.wantsTo)" } ?? "· Claude \(request.wantsTo)") {
            if request.isClassifierBlock {
                ClassifierReason(reason: request.decisionReason)
            }
            if let description = request.description, !description.isEmpty, description != request.summary,
               !(request.filePath.map { description.hasSuffix(($0 as NSString).lastPathComponent) } ?? false) {
                Text(description).foregroundStyle(.secondary)
            }
            CodeBox(text: detail, wraps: true)
            if session.isProjectChat, let file = request.savedFile {
                Label("Dit kan een bestand op je Mac maken of overschrijven: \(file)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            // A command of the chat has no worktree around it (Besluiten, *Projectchat vraagt per commando*).
            if session.isProjectChat, request.command != nil, request.gitHubWriting == nil {
                Text("De projectchat werkt in je eigen map, niet in een worktree: wat dit commando verandert, staat daar meteen.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: 8) {
                Button {
                    model.answer(record, .allow(), summary: String(localized: "Toegestaan"))
                } label: {
                    ShortcutLabel(title: "Eenmalig toestaan")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(isPrimary ? .approve : nil)
                if !rules.isEmpty {
                    if session.isProjectChat {
                        Button("Altijd toestaan in dit project") { model.allowAlways(record) }
                            .help("De projectchat vraagt dit niet meer: \(rules.joined(separator: ", ")). Intrekken doe je in het project-overzicht.")
                    } else {
                        Button("Altijd toestaan in deze repo") { model.allowAlways(record) }
                            .help("Bewaart \(rules.joined(separator: ", ")) voor deze repo; nieuwe sessies krijgen dit mee.")
                    }
                }
                Button("Weigeren…") { denying = true }
                    .popover(isPresented: $denying, arrowEdge: .bottom) { denyForm }
            }
            if let reason = safety.reason {
                Text("\(reason): goedkeuren kan alleen in de app, niet vanuit een melding.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var denyForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Weigeren").font(.headline)
            TextField("Waarom? Claude leest dit (optioneel)", text: $reason, axis: .vertical)
                .lineLimit(2...5)
                .frame(width: 300)
            HStack {
                Spacer()
                Button("Annuleren") { denying = false }
                Button("Weigeren") {
                    let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.answer(record, .deny(message: text.isEmpty ? String(localized: "De gebruiker heeft dit geweigerd.") : text),
                                 summary: text.isEmpty ? String(localized: "Geweigerd") : String(localized: "Geweigerd: \(text)"))
                    denying = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    /// The command, or the file with what changes in it.
    private var detail: String {
        let input = request.input
        switch request.toolName {
        case "Bash":
            return request.command ?? ""
        case "Write":
            let content = input["content"]?.string ?? ""
            return relative(request.filePath ?? "") + "\n\n" + ToolCallRow.clip(content, lines: 30)
        case "Edit":
            let old = ToolCallRow.clip(input["old_string"]?.string ?? "", lines: 12)
            let new = ToolCallRow.clip(input["new_string"]?.string ?? "", lines: 12)
            return relative(request.filePath ?? "") + "\n\n− " + old.replacingOccurrences(of: "\n", with: "\n− ")
                + "\n+ " + new.replacingOccurrences(of: "\n", with: "\n+ ")
        case "MultiEdit":
            let count = input["edits"]?.array?.count ?? 0
            return relative(request.filePath ?? "") + "\n\n" + String(localized: "\(count) wijzigingen")
        default:
            return input.prettyText
        }
    }

    private func relative(_ path: String) -> String {
        let prefix = worktreePath.hasSuffix("/") ? worktreePath : worktreePath + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

/// Why auto mode asks after blocking a call 3 times in a row (spec, *Blokkades van de classifier*). The CLI writes
/// the reason in English.
private struct ClassifierReason: View {
    var reason: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Auto mode hield dit een paar keer op rij tegen en laat jou nu kiezen.", systemImage: "hand.raised.slash")
                .foregroundStyle(.signalOrange)
            if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Question

private struct QuestionCard: View {
    var record: PendingRequest

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var form: QuestionForm

    init(record: PendingRequest) {
        self.record = record
        _form = State(initialValue: QuestionForm(record.request.questions))
    }

    var body: some View {
        RequestFrame(title: form.items.count == 1 ? "Een vraag" : "\(form.items.count) vragen",
                     subtitle: "· wacht \(Format.age(since: record.createdAt))", tint: .signalOrange) {
            ForEach(Array(form.items.enumerated()), id: \.element.id) { index, item in
                questionView(item, index: index)
            }
            HStack(spacing: 10) {
                if form.items.count > 1 {
                    Text("\(form.answeredCount) van \(form.items.count) beantwoord")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("Niet beantwoorden") {
                    model.answer(record, .deny(message: String(localized: "De gebruiker beantwoordt deze vraag niet. Ga verder op eigen inzicht of vraag het anders.")),
                                 summary: String(localized: "Niet beantwoord"))
                }
                // A click on an option or the message field sends the answer: nothing to send from here.
                if !record.isAnsweredInMessageField {
                    Button {
                        submit()
                    } label: {
                        ShortcutLabel(title: "Antwoord sturen")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(isPrimary ? .approve : nil)
                    .disabled(!form.isComplete)
                }
            }
            .padding(.top, 2)
        }
    }

    private func questionView(_ item: QuestionForm.Item, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let header = item.question.header, !header.isEmpty {
                    Text(header)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.signalOrange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .background(Color.signalOrange.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                }
                Text(record.isAnsweredInMessageField ? "kies er één, of typ onderaan je eigen antwoord"
                     : item.question.multiSelect ? "kies er één of meer" : "kies er één")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(item.question.question)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ForEach(item.choices) { choice in
                ChoiceRow(choice: choice, multiSelect: item.question.multiSelect,
                          selected: item.chosen.contains(choice.label)) {
                    form.choose(choice.label, question: index)
                    if form.answersOnClick { submit() }
                }
            }
            if !record.isAnsweredInMessageField {
                TextField("Iets anders typen…", text: Binding(
                    get: { form.items[index].own },
                    set: { form.setOwn($0, question: index) }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if form.isComplete { submit() } }
                    .accessibilityLabel(Text("Eigen antwoord: \(item.question.header ?? item.question.question)"))
            }
        }
        .padding(.vertical, 2)
    }

    private func submit() {
        guard form.isComplete else { return }
        model.answer(record, record.request.answering(form.answers), summary: form.summary)
    }
}

/// One option of a question: a mark, the label with *Aanbevolen*, and what it means.
private struct ChoiceRow: View {
    var choice: QuestionForm.Choice
    var multiSelect: Bool
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: multiSelect
                      ? (selected ? "checkmark.square.fill" : "square")
                      : (selected ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(selected ? Color.signalOrange : Color.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(choice.label).fontWeight(.semibold)
                        if choice.isRecommended {
                            Text("Aanbevolen")
                                .font(.caption2.weight(.semibold))
                                .textCase(.uppercase)
                                .foregroundStyle(Color.signalGreen)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.signalGreen.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    if let description = choice.description, !description.isEmpty {
                        Text(description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(selected ? Color.signalOrange.opacity(0.08) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? Color.signalOrange : Color(nsColor: .separatorColor), lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Plan

private struct PlanCard: View {
    var record: PendingRequest
    var session: Session

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var revising = false
    @State private var feedback = ""

    var body: some View {
        RequestFrame(title: "Plan ter goedkeuring", subtitle: "· Claude schrijft pas code na jouw akkoord", tint: .signalPurple) {
            // The whole plan, without a scroll view of its own: the conversation already scrolls.
            MarkdownText(text: record.request.plan ?? String(localized: "(leeg plan)"))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            FlowLayout(spacing: 8) {
                Button {
                    approve()
                } label: {
                    ShortcutLabel(title: "Akkoord")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(isPrimary ? .approve : nil)
                Button("Aanpassen…") { revising = true }
                    .popover(isPresented: $revising, arrowEdge: .bottom) { reviseForm }
                Button("Afwijzen") {
                    model.answer(record, .deny(message: String(localized: "Het plan is afgewezen. Maak geen nieuw plan en wacht op mijn volgende bericht.")),
                                 summary: String(localized: "Plan afgewezen"))
                }
            }
            Text("Na je akkoord voert Claude het plan uit in auto mode.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var reviseForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plan aanpassen").font(.headline)
            Text("Claude past het plan aan en legt het opnieuw voor.").font(.callout).foregroundStyle(.secondary)
            TextField("Wat moet er anders?", text: $feedback, axis: .vertical)
                .lineLimit(3...8)
                .frame(width: 340)
            HStack {
                Spacer()
                Button("Annuleren") { revising = false }
                Button("Versturen") {
                    model.revisePlan(record, feedback: feedback)
                    revising = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
    }

    private func approve() {
        model.answer(record, record.request.approvingPlan(), summary: String(localized: "Plan akkoord"))
    }
}
