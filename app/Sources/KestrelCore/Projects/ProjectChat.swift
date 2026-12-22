import Foundation

/// The project chat (Besluiten, *Projectchat*): one conversation per project, in the folder of its first repo (the
/// `checkout`, no worktree) with the other repos as `--add-dir`. It only reads: the default mode with read tools, and
/// Kestrel refuses what the CLI still asks. To build something, Claude proposes an agent with `propose_agent`; the
/// app shows it as a card, and only *Starten* on that card starts the agent. With `agents` it sees what the project's
/// agents do, and it can read their worktrees (Besluiten, *Projectchat ziet de agents*).
///
/// The chat is a session like any other (queue, resuming, costs, transcript), with `projectId` set. `AgentHost`
/// hands its launch, permission requests and MCP messages to this type.
@MainActor
public final class ProjectChat {
    public let database: AppDatabase
    public let git: GitService
    public let worktrees: WorktreeService
    public weak var sessions: SessionManager?
    /// A proposal came in or changed: the app redraws its card.
    public var onChange: (@MainActor () -> Void)?
    /// The tree as the app shows it now, for `agents`.
    public var workspace: (@MainActor () -> Workspace)?

    /// The built-in tools of the chat (NOTES, *Projectchat: alleen lezen*). `Write` and `Edit` are not among them.
    public static let tools = ["Read", "Grep", "Glob", "Bash", "WebSearch", "WebFetch", "Agent"]
    /// What Kestrel allows when the CLI asks: looking things up on the web. Everything else it asks for changes
    /// something, or reads outside the project.
    static let allowedWhenAsked: Set<String> = ["WebFetch", "WebSearch"]
    public static let proposeTool = "propose_agent"
    public static let agentsTool = "agents"

    /// Projects whose chat is being started (the checkout is made first).
    private var starting: Set<Int64> = []

    public init(database: AppDatabase, git: GitService, worktrees: WorktreeService, sessions: SessionManager) {
        self.database = database
        self.git = git
        self.worktrees = worktrees
        self.sessions = sessions
    }

    // MARK: The conversation

    /// The project's chat as it runs now: the newest one that is not archived.
    public func session(projectId: Int64) -> Session? {
        sessions?.sessions.last { $0.projectId == projectId && $0.status != .done }
    }

    /// Sends a message to the project's chat; the first message starts it, in the checkout of the project's first
    /// repo. It starts at once: the chat takes no slot of *Agents tegelijk*.
    @discardableResult
    public func send(_ message: UserMessage, projectId: Int64, model: ModelChoice, effort: EffortLevel?) async throws -> Session? {
        guard let sessions, !message.trimmed.isEmpty else { return nil }
        let repos = try database.repos(projectId: projectId)
        if let current = session(projectId: projectId), let id = current.id {
            // A repo that moved to another project takes its folder along: the chat begins anew.
            let repoId = try database.worktree(id: current.worktreeId)?.repoId
            if repos.contains(where: { $0.id == repoId }) {
                sessions.send(message, to: id, delivery: .duringTurn)
                return sessions.session(id)
            }
            sessions.archive(id)
        }
        guard starting.insert(projectId).inserted else { return nil }
        defer { starting.remove(projectId) }
        guard let repo = repos.first else {
            throw ProjectChatError.noRepo
        }
        let checkout = try await worktrees.checkout(for: repo)
        return try sessions.startSession(worktreeId: checkout.id!, prompt: message.text, images: message.images, model: model,
                                         effort: effort, waitForSlot: false, projectId: projectId)
    }

    /// *Nieuw gesprek*: the current chat is archived; the next message starts a new one.
    public func startOver(projectId: Int64) {
        guard let id = session(projectId: projectId)?.id else { return }
        sessions?.archive(id)
    }

    // MARK: Hosting

    func launch(for session: Session, worktree: Worktree, repo: Repo) -> HostedLaunch {
        let projectId = session.projectId ?? -1
        let repos = (try? database.repos(projectId: projectId)) ?? []
        let others = repos.filter { $0.id != repo.id }
        let project = (try? database.project(id: projectId))?.name ?? repo.name
        // The agents' worktrees, to read their code; a folder that is not there yet does no harm (NOTES).
        var folders = others.map(\.url)
        for root in ([repo] + others).map(\.worktreeRootURL) where !folders.contains(root) { folders.append(root) }
        return HostedLaunch(systemPrompt: Self.role(project: project, repo: repo, others: others), tools: Self.tools,
                            allowedTools: ["mcp__\(AgentHost.serverName)"], additionalDirectories: folders,
                            mcpServers: [AgentHost.serverName], usesRepoRules: false)
    }

    /// Answers every request itself, so none waits for the user: the web is allowed, the rest refused with a reason
    /// Claude can work with.
    func decide(_ request: PermissionRequest) -> HostDecision {
        if Self.allowedWhenAsked.contains(request.toolName) {
            return .answer(.allow(), summary: localized("toegestaan (de projectchat mag het web op)"))
        }
        return .answer(.deny(message: Self.refusal), summary: localized("geweigerd (de projectchat leest alleen)"))
    }

    static var refusal: String {
        localized("""
            De projectchat leest alleen: Kestrel weigert wat iets verandert of buiten het project leest. Probeer het niet \
            op een andere manier. Moet dit werk gebeuren, stel dan een agent voor met propose_agent.
            """)
    }

    func handleMCP(message: JSONValue, sessionId: Int64) async -> JSONValue? {
        let toolUseId = message["params"]?["_meta"]?["claudecode/toolUseId"]?.string
        return await Self.server.reply(to: message) { name, arguments in
            switch name {
            case Self.proposeTool: await self.propose(arguments, toolUseId: toolUseId, sessionId: sessionId)
            case Self.agentsTool: await self.agents(sessionId: sessionId)
            default: .error(localized("Onbekende tool: \(name)"))
            }
        }
    }

    static let server = MCPToolServer(name: AgentHost.serverName, version: "1", tools: [
        .init(name: proposeTool, description: localized("""
            Stel de gebruiker een agent voor die het werk doet. Kestrel toont het voorstel als kaart in de chat; de \
            agent start pas als de gebruiker daar op Starten klikt. Hij krijgt een eigen worktree en branch, en alleen \
            de opdracht als eerste bericht.
            """),
              inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": .string(localized("Korte naam voor de agent en zijn branch, bijv. dark-mode"))],
                    "prompt": ["type": "string", "description": .string(localized("""
                        De opdracht, volledig: de agent weet niets van dit gesprek. Noem wat er moet gebeuren en waarom, \
                        welke bestanden en bestaande code ertoe doen, en wanneer het klaar is
                        """))],
                    "repo": ["type": "string", "description": .string(localized("De naam van de repo waarin de agent werkt; alleen nodig als het project meer repo's heeft"))],
                    "base": ["type": "string", "description": .string(localized("Optioneel: waar de branch vanaf begint, bijv. origin/feat/x; anders de standaard (origin/main)"))],
                    "model": ["type": "string", "enum": ModelAdvice.modelValues,
                              "description": .string(localized("Het model dat bij deze opdracht past; de gebruiker kan op de kaart een ander kiezen"))],
                    "model_reason": ["type": "string", "description": .string(localized("Waarom dit model, in één korte zin voor de gebruiker"))],
                    "effort": ["type": "string", "enum": ModelAdvice.effortValues,
                               "description": .string(localized("Optioneel; anders de standaard van Claude Code"))],
                ],
                "required": ["name", "prompt", "model", "model_reason"],
              ]),
        .init(name: agentsTool, description: localized("""
            De agents van dit project en hoe ze ervoor staan: per agent de status zoals Kestrel hem toont, sinds \
            wanneer, wat hij nu doet of waarop hij wacht, zijn opdracht, takenlijst en laatste antwoord, signalen \
            (conflict, vastloper), branch, basis, map, PR, en de git-stand: niet-gecommitte bestanden, commits voor en \
            achter op zijn basis, zijn laatste commits en de bestanden die hij sinds zijn basis veranderde. \
            Gebruik dit als de gebruiker vraagt hoe het ervoor staat, wat er nog moet of wat een agent doet.
            """), inputSchema: ["type": "object", "properties": [:]]),
    ])

    // MARK: agents

    private func agents(sessionId: Int64) async -> MCPToolServer.ToolResult {
        guard let projectId = sessions?.session(sessionId)?.projectId else {
            return .error(localized("Kestrel kent deze sessie niet meer."))
        }
        guard let workspace = workspace?() else {
            return .error(localized("Kestrel kan de agents nu niet laten zien."))
        }
        let report = await ProjectAgents.report(projectId: projectId, workspace: workspace, sessions: sessions, git: git)
        guard report["agents"]?.array?.isEmpty == false else {
            return MCPToolServer.ToolResult(localized("Dit project heeft geen agents."))
        }
        return MCPToolServer.ToolResult(report.prettyText)
    }

    // MARK: propose_agent

    private func propose(_ arguments: JSONValue, toolUseId: String?, sessionId: Int64) async -> MCPToolServer.ToolResult {
        guard let toolUseId, !toolUseId.isEmpty else {
            return .error(localized("Kestrel kan dit voorstel niet tonen: de aanroep heeft geen id."))
        }
        guard let session = sessions?.session(sessionId), let projectId = session.projectId else {
            return .error(localized("Kestrel kent deze sessie niet meer."))
        }
        let name = (arguments["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = (arguments["prompt"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !prompt.isEmpty else { return .error(localized("Geef een naam en een opdracht.")) }
        let repos = (try? database.repos(projectId: projectId)) ?? []
        guard let first = repos.first else { return .error(localized("Dit project heeft geen repo.")) }
        var repo = first
        if let wanted = arguments["repo"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty {
            guard let match = repos.first(where: { $0.name.compare(wanted, options: [.caseInsensitive]) == .orderedSame }) else {
                return .error(localized("Onbekende repo \(wanted). De repo's van dit project: \(repos.map(\.name).joined(separator: ", "))."))
            }
            repo = match
        }
        var base: String?
        if let wanted = arguments["base"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty {
            guard (try? await git.refExists(wanted, in: repo.url)) == true else {
                return .error(localized("\(wanted) bestaat niet in \(repo.name). Laat base weg voor de standaard, of noem een bestaande branch zoals origin/main."))
            }
            base = wanted
        }
        let advice: ModelAdvice
        do {
            advice = try ModelAdvice(arguments)
        } catch {
            return .error(error.localizedDescription)
        }
        // Without a model the card shows the standard one, and a reason would be about nothing.
        let reason = (arguments["model_reason"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let proposal = AgentProposal(toolUseId: toolUseId, sessionId: sessionId, name: name, prompt: prompt,
                                     repoId: repos.count > 1 ? repo.id : nil, base: base, model: advice.model,
                                     effort: advice.effort,
                                     modelReason: advice.model == nil || reason.isEmpty ? nil : reason)
        do {
            try database.save(proposal)
        } catch {
            return .error(localized("Kestrel kon het voorstel niet bewaren: \(error.localizedDescription)"))
        }
        onChange?()
        return MCPToolServer.ToolResult(localized("""
            Het voorstel staat als kaart in de chat. De agent start pas als de gebruiker daar op Starten klikt; de \
            gebruiker kan naam, opdracht, basis en model nog aanpassen. Herhaal de opdracht niet in je antwoord.
            """))
    }

    // MARK: Proposals

    public func proposal(toolUseId: String) -> AgentProposal? {
        try? database.proposal(toolUseId: toolUseId)
    }

    /// *Niet nu*.
    public func dismiss(toolUseId: String) {
        guard var proposal = proposal(toolUseId: toolUseId), proposal.state == .open else { return }
        proposal.state = .dismissed
        proposal.decidedAt = Date()
        try? database.save(proposal)
        onChange?()
    }

    /// *Toch bekijken*: a proposal put aside is open again.
    public func reopen(toolUseId: String) {
        guard var proposal = proposal(toolUseId: toolUseId), proposal.state == .dismissed else { return }
        proposal.state = .open
        proposal.decidedAt = nil
        try? database.save(proposal)
        onChange?()
    }

    /// The agent started with the proposal as the user changed it on the card; the chat gets a line about it.
    public func started(_ proposal: AgentProposal, worktree: Worktree, as name: String) {
        var proposal = proposal
        proposal.state = .started
        proposal.worktreeId = worktree.id
        proposal.decidedAt = Date()
        try? database.save(proposal)
        if let session = sessions?.session(proposal.sessionId) {
            sessions?.addNotice(localized("Agent \(name) gestart op branch \(worktree.branch)."), worktreeId: session.worktreeId)
        }
        onChange?()
    }

    /// The draft that *Starten* turns into an agent: the proposal with what the user changed on the card.
    public func draft(for proposal: AgentProposal, projectId: Int64, model: ModelChoice, effort: EffortLevel?) -> AgentDraft? {
        let repos = (try? database.repos(projectId: projectId)) ?? []
        guard let repo = repos.first(where: { $0.id == proposal.repoId }) ?? repos.first, let repoId = repo.id else { return nil }
        return AgentDraft(projectId: projectId, repoId: repoId, name: proposal.name, base: proposal.base, model: model,
                          effort: effort)
    }

    // MARK: Role

    static func role(project: String, repo: Repo, others: [Repo]) -> String {
        let more = others.isEmpty
            ? ""
            : "\n" + localized("Het project heeft ook deze repo's, die je kunt lezen: \(others.map { "\($0.name) (\($0.path))" }.joined(separator: ", ")). Noem in propose_agent de repo waarin de agent werkt.")
        return localized("""
            Je bent de projectchat van project \(project) in Kestrel. De gebruiker stelt je hier vragen over de code en \
            bespreekt wat er moet gebeuren. Je werkt in de map van repo \(repo.name) zelf, op de branch die daar uitstaat.
            Je leest alleen: lees en doorzoek de code en draai commando's die niets veranderen, zoals git log, git diff \
            of git status. Wat iets verandert (bestanden, branches, commits, installeren) weigert Kestrel; probeer het \
            dan niet op een andere manier.
            Wil de gebruiker iets laten bouwen of veranderen, stel dan een agent voor met de tool propose_agent. Kestrel \
            toont het voorstel als kaart; de agent start pas als de gebruiker daar op Starten klikt, ook als hij in de \
            chat "start maar" typt: wijs dan op de kaart. De agent krijgt een eigen worktree en branch en alleen jouw \
            opdracht als eerste bericht, niet dit gesprek. Schrijf de opdracht dus zo dat hij op zichzelf staat: wat er \
            moet gebeuren en waarom, welke bestanden en bestaande code ertoe doen, en wanneer het klaar is. Stel per \
            stuk werk één agent voor; is het groot, dan kan die agent zelf delen uitbesteden.
            Vraagt de gebruiker hoe het ervoor staat, wat er nog moet of wat een agent doet, kijk dan met de tool agents: \
            die geeft de stand zoals Kestrel hem nu kent. De code van een agent lees je in zijn map (Read, Grep, Glob); \
            git-commando's in die mappen weigert Kestrel, de git-stand staat al in agents. Je stuurt agents geen \
            berichten en start of stopt ze niet; zeg de gebruiker wat hij in Kestrel kan doen.
            """) + "\n" + modelLine + "\n" + ModelAdvice.guide + "\n" + AgentHost.questionsLine + more
    }

    /// The proposal names a model, so an assignment that is small does not run on the heaviest one by itself.
    static var modelLine: String {
        localized("""
            Noem in elk voorstel ook het model dat bij de opdracht past, met in model_reason één korte zin waarom. De \
            gebruiker ziet je keuze op de kaart en kan een ander model kiezen.
            """)
    }
}

public enum ProjectChatError: Error, LocalizedError, Equatable {
    case noRepo

    public var errorDescription: String? {
        switch self {
        case .noRepo: localized("Dit project heeft geen repo.")
        }
    }
}
