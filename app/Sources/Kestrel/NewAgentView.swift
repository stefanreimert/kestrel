import SwiftUI
import KestrelCore

/// A new agent (Nieuw.html): an empty chat in a project. A name above the field (not required), below it the base,
/// the model and, in a project with more repos, the repo. The first message makes the worktree and starts the agent.
struct NewAgentView: View {
    var draft: AgentDraft

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var images: [PromptImage] = []
    @State private var problem: String?
    /// What the chosen repo can start from; the first is its default start point.
    @State private var bases: [String] = []

    private var repo: Repo? { model.repo(id: draft.repoId) }
    private var repos: [Repo] { model.repos(projectId: draft.projectId) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                intro
                    .frame(maxWidth: 520)
                    .padding(32)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            Divider()
            composer
        }
        .task(id: draft.repoId) { await loadBases() }
        .onChange(of: text) { problem = nil }
        .onChange(of: images) { problem = nil }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Crumb(parts: [model.project(id: draft.projectId)?.name ?? "", String(localized: "nieuwe agent")])
            HStack(alignment: .firstTextBaseline) {
                TextField("Naam van de agent, voor jezelf", text: Binding(
                    get: { draft.name },
                    set: { var changed = draft; changed.name = $0; model.update(changed) }))
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .disabled(draft.isStarting)
                Spacer()
                Button("Weggooien") { model.discard(draft) }
                    .disabled(draft.isStarting)
                    .help("Deze nieuwe agent weghalen; er is nog niets gemaakt")
            }
        }
    }

    // MARK: Intro

    private var intro: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Wat gaan we doen?").font(.title.weight(.semibold))
                Text("Typ wat je wilt, of plak een link, een issue of tekst van een collega.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                step(1, "Bij je eerste bericht krijgt de agent een eigen worktree, branch en poort. De naam van de branch komt uit de naam of uit wat je schrijft.")
                step(2, "Is het werk groot, dan besteedt hij delen uit aan agents met een eigen worktree. Je ziet ze links onder hem verschijnen. Aan het eind maakt hij één PR.")
                step(3, "Klik op een agent om alles te zien wat Claude doet, zoals in de terminal.")
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .frame(width: 18, height: 18)
                .background(Color.secondary.opacity(0.15), in: Circle())
            Text(text).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    if !images.isEmpty {
                        AttachmentStrip(images: $images)
                    }
                    PromptTextView(text: $text, acceptsImages: true, submitsOnReturn: true, maxLines: 10,
                                   focusOnAppear: true, onImages: attach, onSubmit: start)
                        .padding(.horizontal, -5)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Wat gaan we doen?")
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                .help(promptAttachmentHelp)
                .disabled(draft.isStarting)
                Button("Start", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.approve)
                    .disabled(!canStart)
                    .help("Starten (↩ of ⌘↩; ⌥↩ voor een nieuwe regel)")
            }
            if let problem {
                AttachmentProblem(text: problem)
            }
            HStack(spacing: 12) {
                if repos.count > 1 { repoMenu }
                baseMenu
                modelMenu
                Spacer()
                if draft.isStarting {
                    ProgressView().controlSize(.small)
                    Text("Worktree maken…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("↩ start").font(.caption).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .disabled(draft.isStarting)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var repoMenu: some View {
        Menu {
            ForEach(repos) { repo in
                Button {
                    guard let id = repo.id else { return }
                    var changed = draft
                    changed.repoId = id
                    changed.base = nil
                    model.update(changed)
                } label: {
                    if repo.id == draft.repoId { Label(repo.name, systemImage: "checkmark") } else { Text(repo.name) }
                }
            }
        } label: {
            Text("in \(repo?.name ?? "")")
        }
        .fixedSize()
        .help("De repo waar de worktree van de agent in komt")
    }

    private var baseMenu: some View {
        let current = draft.base ?? bases.first ?? repo.map { "origin/\($0.defaultBranch)" } ?? ""
        return Menu {
            ForEach(bases, id: \.self) { ref in
                Button {
                    var changed = draft
                    changed.base = ref == bases.first ? nil : ref
                    model.update(changed)
                } label: {
                    if ref == current { Label(ref, systemImage: "checkmark") } else { Text(ref) }
                }
            }
        } label: {
            Text("vanaf \(AgentDraft.baseName(current))")
        }
        .fixedSize()
        .help("Waar de branch van de agent begint")
    }

    private var modelMenu: some View {
        Menu {
            Section("Model") {
                ForEach(ModelChoice.allCases) { choice in
                    Button {
                        var changed = draft
                        changed.model = choice
                        model.update(changed)
                    } label: {
                        let title = "\(choice.shortName) · \(Self.purpose(choice))"
                        if choice == draft.model { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            }
        } label: {
            Text(draft.model.shortName)
        }
        .fixedSize()
        .help("Het model van deze agent; je kunt het later in de chat wisselen")
    }

    private static func purpose(_ choice: ModelChoice) -> String {
        switch choice {
        case .opus: String(localized: "zwaar werk")
        case .sonnet: String(localized: "standaard")
        case .haiku: String(localized: "snel en licht")
        }
    }

    // MARK: Actions

    private var canStart: Bool {
        !draft.isStarting && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    private func start() {
        guard canStart else { return }
        let message = UserMessage(text: text, images: images)
        Task { _ = await model.start(draft, message: message) }
    }

    private func attach(_ inputs: [PromptImageInput]) {
        Task { problem = await attachImages(inputs, to: $images) }
    }

    private func loadBases() async {
        guard let repo, let service = model.worktreeService else { return }
        bases = await service.bases(for: repo)
    }
}
