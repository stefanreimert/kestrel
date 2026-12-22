import SwiftUI
import KestrelCore

/// *Nalopen* in the side column of a main agent: a button per skill of the repo (*Na deze beurt* while Claude is busy)
/// and what each run gave (Besluiten, *Nalopen*).
struct ReviewSkillsBox: View {
    var session: Session
    var worktree: Worktree
    /// Some of its agents still work: the box stands under *Zijn agents* and says what it waits for.
    var agentsOut = false

    @Environment(AppModel.self) private var model

    /// For a main agent whose branch has changes, or once a skill ran in it.
    static func shows(_ worktree: Worktree, model: AppModel) -> Bool {
        guard worktree.parentWorktreeId == nil, worktree.status != .removed, worktree.status != .checkout,
              let id = worktree.id, model.reviewSkills != nil else { return false }
        if model.reviewSkills?.runs[id]?.isEmpty == false { return true }
        return model.signalMonitor?.signals[worktree.repoId]?.worktree(id).map { !$0.files.isEmpty } ?? false
    }

    private var repo: Repo? { model.repo(id: worktree.repoId) }

    /// The skills of the repo, then others that ran here.
    private var skills: [String] {
        let chosen = repo?.reviewSkillNames ?? ReviewSkills.defaults
        let ran = (model.reviewSkills?.runs[worktree.id ?? -1] ?? [:]).keys.filter { !chosen.contains($0) }.sorted()
        return chosen + ran
    }

    var body: some View {
        SideHeading(title: "Nalopen", trailing: agentsOut ? String(localized: "als zijn agents klaar zijn") : nil)
        ForEach(skills, id: \.self) { skill in
            ReviewSkillRow(session: session, worktree: worktree, skill: skill)
        }
        moreSkills
    }

    /// *Meer skills…*: what the CLI named at its start, and the way to choose the repo's skills.
    private var moreSkills: some View {
        let runtime = model.sessions?.runtime(session.id ?? -1)
        let more = ReviewSkills.more(skills: runtime?.skills ?? [], slashCommands: runtime?.slashCommands ?? [],
                                     excluding: skills)
        let busy = model.reviewSkills?.busySkill(worktreeId: worktree.id ?? -1) != nil
        return Menu("Meer skills…") {
            if more.isEmpty {
                Text("Claude noemt zijn skills zodra de sessie draait")
            }
            ForEach(more.filter { !$0.contains(":") }, id: \.self) { skill in
                Button("/" + skill) { start(skill) }.disabled(busy)
            }
            let plugins = more.filter { $0.contains(":") }
            if !plugins.isEmpty {
                Menu("Uit plugins") {
                    ForEach(plugins, id: \.self) { skill in
                        Button("/" + skill) { start(skill) }.disabled(busy)
                    }
                }
            }
            Divider()
            Button("Skills kiezen voor deze repo…") { model.repoSettings = repo }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.caption)
    }

    private func start(_ skill: String) {
        guard let id = worktree.id else { return }
        model.reviewSkills?.start(skill, worktreeId: id)
    }
}

/// The runs of *Nalopen* under *Controles* in *Wijzigingen*.
struct ReviewSkillRows: View {
    var session: Session
    var worktreeId: Int64

    @Environment(AppModel.self) private var model

    var body: some View {
        if let worktree = model.worktree(id: worktreeId) {
            let skills = (model.reviewSkills?.runs[worktreeId] ?? [:]).keys.sorted()
            ForEach(skills, id: \.self) { skill in
                ReviewSkillRow(session: session, worktree: worktree, skill: skill)
            }
        }
    }
}

/// One skill: its state, its button, and for `/code-review` the findings with *Laat Claude oplossen* and *Negeren*.
private struct ReviewSkillRow: View {
    var session: Session
    var worktree: Worktree
    var skill: String

    @Environment(AppModel.self) private var model
    @State private var showsAnswer = false

    private var id: Int64 { worktree.id ?? -1 }
    private var run: ReviewSkills.Run? { model.reviewSkills?.run(skill, worktreeId: id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The button goes under the name when both do not fit next to each other.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    icon
                    name
                    Spacer(minLength: 4)
                    action.controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        icon
                        name
                    }
                    action.controlSize(.small).padding(.leading, 20)
                }
            }
            caption
            if let outcome = run?.outcome, let findings = outcome.findings, !findings.isEmpty,
               !outcome.dismissed, !outcome.sentToClaude {
                findingList(findings)
            }
        }
    }

    private var name: some View {
        Text(verbatim: "/" + skill).font(.system(.callout, design: .monospaced).weight(.medium))
            .lineLimit(1).truncationMode(.middle)
    }

    // MARK: State

    @ViewBuilder private var icon: some View {
        Group {
            switch run?.state {
            case .running?: ProgressView().controlSize(.mini)
            case .waiting?: Image(systemName: "hourglass").foregroundStyle(.secondary)
            case .done(let outcome)?:
                Image(systemName: outcome.isStale ? "clock.arrow.circlepath" : "checkmark.circle.fill")
                    .foregroundStyle(outcome.isStale ? Color.signalOrange : Color.signalGreen)
            case .failed?: Image(systemName: "xmark.circle.fill").foregroundStyle(Color.signalRed)
            case nil: Image(systemName: "circle").foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .frame(width: 14)
    }

    @ViewBuilder private var caption: some View {
        switch run?.state {
        case nil:
            if let text = Self.description(skill) {
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .waiting?:
            Text("Draait na deze beurt").font(.caption).foregroundStyle(.secondary)
        case .running(let since)?:
            Text("loopt · \(Text(since, style: .relative))").font(.caption).foregroundStyle(.secondary)
        case .failed(let message)?:
            Text(message).font(.caption).foregroundStyle(Color.signalRed).fixedSize(horizontal: false, vertical: true)
        case .done(let outcome)?:
            Button { showsAnswer = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(outcome.summary).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                    if let note = note(outcome) {
                        Text(note).font(.caption).foregroundStyle(outcome.isStale ? Color.signalOrange : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Toon het hele antwoord")
            .popover(isPresented: $showsAnswer) {
                ScrollView {
                    MarkdownText(text: outcome.text).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .frame(width: 440, height: 320)
            }
        }
    }

    private func note(_ outcome: ReviewSkills.Outcome) -> String? {
        if outcome.isStale { return String(localized: "Verouderd: de branch is daarna veranderd") }
        if outcome.sentToClaude { return String(localized: "Gestuurd naar Claude") }
        if outcome.dismissed { return String(localized: "Genegeerd") }
        return nil
    }

    static func description(_ skill: String) -> String? {
        switch skill {
        case "simplify": String(localized: "Maakt de code van de branch eenvoudiger en past hem aan.")
        case "code-review": String(localized: "Zoekt fouten en stelt voor; jij kiest wat Claude oplost.")
        case "security-review": String(localized: "Zoekt beveiligingsproblemen in de wijzigingen.")
        default: nil
        }
    }

    // MARK: Button

    @ViewBuilder private var action: some View {
        let skills = model.reviewSkills
        let other = skills?.busySkill(worktreeId: id).map { $0 != skill } ?? false
        let busy = model.sessions?.isWorking(worktreeId: id) == true
        switch run?.state {
        case .waiting?:
            Button("Niet na deze beurt") { skills?.cancel(skill, worktreeId: id) }
                .fixedSize()
        case .running?:
            EmptyView()
        default:
            let title = busy ? String(localized: "Na deze beurt")
                : run == nil ? String(localized: "Draaien") : String(localized: "Opnieuw")
            if skill == "code-review" {
                Menu {
                    Section("Hoe grondig") {
                        ForEach(ReviewSkills.Depth.allCases) { depth in
                            Button { skills?.start(skill, depth: depth, worktreeId: id) } label: {
                                Text(verbatim: "\(depth.title) (\(depth.rawValue))")
                            }
                        }
                    }
                } label: {
                    Text(title)
                } primaryAction: {
                    skills?.start(skill, depth: run?.depth ?? .medium, worktreeId: id)
                }
                .fixedSize()
                .disabled(other)
                .help(busy ? "Draait zodra Claude klaar is met deze beurt" : "Stuurt /code-review naar de agent; het menu kiest hoe grondig")
            } else {
                Button(title) { skills?.start(skill, worktreeId: id) }
                    .fixedSize()
                    .disabled(other)
                    .help(busy ? "Draait zodra Claude klaar is met deze beurt" : "Stuurt /\(skill) naar de agent")
            }
        }
    }

    // MARK: Findings

    private func findingList(_ findings: [ReviewSkills.Finding]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(findings) { finding in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(finding.severity.title)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(color(finding.severity).opacity(0.18), in: Capsule())
                            .foregroundStyle(color(finding.severity))
                        Button(finding.location) {
                            if let sessionId = session.id { model.showInChanges(finding.file, sessionId: sessionId, worktreeId: id) }
                        }
                        .buttonStyle(.link)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                        .help("Open in Wijzigingen")
                    }
                    Text(finding.shortSummary ?? finding.summary)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(finding.failureScenario.map { finding.summary + "\n\n" + $0 } ?? finding.summary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { findingButtons }
                VStack(alignment: .leading, spacing: 4) { findingButtons }
            }
            .controlSize(.small)
        }
        .padding(.leading, 20)
    }

    @ViewBuilder private var findingButtons: some View {
        Button("Laat Claude oplossen") { model.reviewSkills?.fix(skill, worktreeId: id) }
            .help("Eén bericht aan de agent: los op wat klopt en draai de tests")
        Button("Negeren") { model.reviewSkills?.dismiss(skill, worktreeId: id) }
    }

    private func color(_ severity: ReviewSkills.Finding.Severity) -> Color {
        switch severity {
        case .important: .signalRed
        case .nit: .secondary
        case .preExisting, .other: .signalOrange
        }
    }
}
