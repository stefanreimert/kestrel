import SwiftUI
import KestrelCore

/// What Claude waits on, at the end of the conversation: a permission request (Main.html), a question or a plan
/// (PlanEnVraag.html).
struct RequestCard: View {
    var record: PendingRequest
    var session: Session
    var worktreePath: String

    var body: some View {
        switch record.kind {
        case .tool: ApprovalCard(record: record, session: session, worktreePath: worktreePath)
        case .question: QuestionCard(record: record)
        case .plan: PlanCard(record: record, session: session)
        case .model: ModelCard(record: record)
        }
    }
}

// MARK: - Ander model

/// A subagent wants a heavier model while the budget runs low (Kaarten.html, *Ander model*).
private struct ModelCard: View {
    var record: PendingRequest

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model

    private var request: PermissionRequest { record.request }
    private var choice: (requested: ModelChoice, current: ModelChoice, options: [ModelChoice])? {
        model.sessions?.modelOptions(record)
    }
    private var agent: String {
        request.input["subagent_type"]?.string ?? request.input["description"]?.string ?? "agent"
    }

    var body: some View {
        RequestFrame(title: "Ander model", subtitle: "· \(agent) wil naar \(choice?.requested.shortName ?? "?")") {
            if let choice {
                HStack(spacing: 6) {
                    Text(choice.current.shortName)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(choice.requested.shortName).fontWeight(.semibold)
                }
            }
            if let reason = request.input["description"]?.string, !reason.isEmpty, reason != agent {
                Text(reason).foregroundStyle(.secondary)
            }
            Text("Meestal kiest de agent dit zelf. Nu vraagt Kestrel het jou, omdat het budget bijna op is. \(record.details ?? "")")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let choice {
                FlowLayout(spacing: 8) {
                    ForEach(choice.options) { option in
                        let label: LocalizedStringKey = option == choice.current ? "Bij \(option.shortName) houden" : "Naar \(option.shortName)"
                        if option == choice.options.first {
                            Button { choose(option) } label: { ShortcutLabel(title: label) }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(isPrimary ? .approve : nil)
                        } else {
                            Button(label) { choose(option) }
                        }
                    }
                }
            }
        }
    }

    private func choose(_ option: ModelChoice) {
        guard let id = record.id else { return }
        if model.sessions?.chooseModel(id, option) != true {
            model.show(String(localized: "Deze vraag is al beantwoord of vervallen."))
        }
        model.notifier.updateBadge()
    }
}

/// The frame all three cards share: tinted, with a dot and a heading.
private struct RequestFrame<Content: View>: View {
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.35)))
        .padding(.top, 4)
    }
}

/// "⌘↩" next to a button title, on the card that has the shortcut.
private struct ShortcutLabel: View {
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
        return model.sessions?.agentTree(record.sessionId).node(agentId)?.title ?? "agent"
    }

    var body: some View {
        RequestFrame(title: "Toestemming nodig", subtitle: subagent.map { "· subagent \($0) \(request.wantsTo)" } ?? "· Claude \(request.wantsTo)") {
            if let description = request.description, !description.isEmpty, description != request.summary,
               !(request.filePath.map { description.hasSuffix(($0 as NSString).lastPathComponent) } ?? false) {
                Text(description).foregroundStyle(.secondary)
            }
            CodeBox(text: detail)
            FlowLayout(spacing: 8) {
                Button {
                    model.answer(record, .allow(), summary: String(localized: "Toegestaan"))
                } label: {
                    ShortcutLabel(title: "Eenmalig toestaan")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(isPrimary ? .approve : nil)
                if !rules.isEmpty {
                    Button("Altijd toestaan in deze repo") { model.allowAlways(record) }
                        .help("Bewaart \(rules.joined(separator: ", ")) voor deze repo; nieuwe sessies krijgen dit mee.")
                }
                if request.suggestsAcceptEdits && !session.planOnly {
                    Button("Edits automatisch") {
                        model.answer(record, .allow(updates: [.setMode(.acceptEdits)]), summary: String(localized: "Toegestaan · Edits automatisch"))
                    }
                    .help("Sta dit toe en laat Claude in deze sessie voortaan zonder vragen bestanden bewerken")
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

// MARK: - Question

private struct QuestionCard: View {
    var record: PendingRequest

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var chosen: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]

    private var questions: [Question] { record.request.questions }

    var body: some View {
        RequestFrame(title: "Claude heeft een vraag", subtitle: questions.count > 1 ? "· \(questions.count) vragen" : nil, tint: .signalBlue) {
            ForEach(questions) { question in
                questionView(question)
            }
            FlowLayout(spacing: 8) {
                Button {
                    submit()
                } label: {
                    ShortcutLabel(title: "Antwoorden")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(isPrimary ? .approve : nil)
                .disabled(!complete)
                Button("Niet beantwoorden") {
                    model.answer(record, .deny(message: String(localized: "De gebruiker beantwoordt deze vraag niet. Ga verder op eigen inzicht of vraag het anders.")),
                                 summary: String(localized: "Niet beantwoord"))
                }
            }
        }
    }

    private func questionView(_ question: Question) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header, !header.isEmpty {
                Text(header.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(question.question).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            ForEach(question.options) { option in
                let selected = chosen[question.question, default: []].contains(option.label)
                Button {
                    toggle(option.label, in: question)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: question.multiSelect
                              ? (selected ? "checkmark.square.fill" : "square")
                              : (selected ? "largecircle.fill.circle" : "circle"))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label)
                            if let description = option.description, !description.isEmpty {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            HStack(spacing: 6) {
                Text("Anders:").foregroundStyle(.secondary)
                TextField("Eigen antwoord", text: Binding(
                    get: { other[question.question, default: ""] },
                    set: { text in
                        other[question.question] = text
                        // One answer for a single choice: typing replaces the option.
                        if !question.multiSelect, !text.isEmpty { chosen[question.question] = [] }
                    }))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            }
        }
        .padding(.vertical, 2)
    }

    private func toggle(_ label: String, in question: Question) {
        var set = chosen[question.question, default: []]
        if question.multiSelect {
            if set.contains(label) { set.remove(label) } else { set.insert(label) }
        } else {
            set = [label]
            other[question.question] = ""
        }
        chosen[question.question] = set
    }

    private func answer(for question: Question) -> String {
        let picked = question.options.map(\.label).filter { chosen[question.question, default: []].contains($0) }
        let typed = other[question.question, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        return Question.join(picked + [typed])
    }

    private var complete: Bool {
        !questions.isEmpty && questions.allSatisfy { !answer(for: $0).isEmpty }
    }

    private func submit() {
        guard complete else { return }
        var answers: [String: String] = [:]
        for question in questions { answers[question.question] = answer(for: question) }
        let summary = questions.map { answers[$0.question] ?? "" }.joined(separator: "; ")
        model.answer(record, record.request.answering(answers), summary: summary)
    }
}

// MARK: - Plan

private struct PlanCard: View {
    var record: PendingRequest
    var session: Session

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var mode: PermissionMode = .acceptEdits
    @State private var revising = false
    @State private var feedback = ""

    var body: some View {
        RequestFrame(title: "Plan ter goedkeuring", subtitle: "· Claude schrijft pas code na jouw akkoord", tint: .signalPurple) {
            // The whole plan, without a scroll view of its own: the conversation already scrolls.
            MarkdownText(text: record.request.plan ?? String(localized: "(leeg plan)"))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            if session.planOnly {
                Text("Een andere sessie schrijft al in deze worktree. Na akkoord maakt Kestrel een eigen worktree waarin een nieuwe sessie het plan bouwt; deze sessie wordt dan gearchiveerd.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: 8) {
                Button {
                    approve()
                } label: {
                    ShortcutLabel(title: session.planOnly ? "Akkoord, bouw in eigen worktree" : "Akkoord")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(isPrimary ? .approve : nil)
                .disabled(model.buildingPlans.contains(record.id ?? -1))
                Button("Aanpassen…") { revising = true }
                    .popover(isPresented: $revising, arrowEdge: .bottom) { reviseForm }
                Button("Afwijzen") {
                    model.answer(record, .deny(message: String(localized: "Het plan is afgewezen. Maak geen nieuw plan en wacht op mijn volgende bericht.")),
                                 summary: String(localized: "Plan afgewezen"))
                }
                Picker("Daarna:", selection: $mode) {
                    ForEach([PermissionMode.default, .acceptEdits, .auto]) { Text($0.displayName).tag($0) }
                }
                .fixedSize()
                .help("De modus waarin Claude het plan uitvoert")
            }
        }
        .onAppear {
            let preferred = session.permissionMode != .plan ? session.permissionMode : model.settings.defaultPermissionMode
            mode = preferred == .plan ? .acceptEdits : preferred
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
        if session.planOnly {
            model.buildPlanInOwnWorktree(record, mode: mode)
        } else {
            model.answer(record, record.request.approvingPlan(mode: mode), summary: String(localized: "Plan akkoord · \(mode.displayName)"))
        }
    }
}
