import Foundation

/// Drives every agent's launch and gives a main agent Kestrel's tools (spec, *Hoofdagent en uitbestede agents*):
/// `delegate`, `agents`, `send_to_agent`, `stop_agent` and `finish_agent`, as the SDK-MCP server `kestrel` over its
/// own stdin/stdout. A delegated agent has only `connect`, which asks the user to log in to a connection. Both start with
/// `--allowedTools mcp__kestrel` and get their role with `--append-system-prompt`.
@MainActor
public final class AgentHost: SessionHost {
    public nonisolated static let serverName = "kestrel"

    public let database: AppDatabase
    public let git: GitService
    public var worktrees: WorktreeService
    public weak var sessions: SessionManager?
    /// Runs the setup script of a new worktree; the app shows its output while it runs.
    public var runSetup: @MainActor (Worktree) async -> Void
    /// A delegated agent was made or finished: the app reloads its worktrees.
    public var onChange: (@MainActor () -> Void)?
    /// The project chats, which this host also drives (Besluiten, *Projectchat*).
    public let projectChat: ProjectChat

    public init(database: AppDatabase, git: GitService, worktrees: WorktreeService, sessions: SessionManager) {
        self.database = database
        self.git = git
        self.worktrees = worktrees
        self.sessions = sessions
        projectChat = ProjectChat(database: database, git: git, worktrees: worktrees, sessions: sessions)
        let service = worktrees
        runSetup = { worktree in
            guard let repo = try? service.database.repo(id: worktree.repoId) else { return }
            _ = try? await service.runSetup(worktree, repo: repo)
        }
    }

    // MARK: SessionHost

    public func launch(for session: Session, worktree: Worktree, repo: Repo) -> HostedLaunch? {
        if session.isProjectChat { return projectChat.launch(for: session, worktree: worktree, repo: repo) }
        if let parentId = worktree.parentWorktreeId {
            let parent = try? database.worktree(id: parentId)
            return HostedLaunch(systemPrompt: Self.delegatedRole(worktree: worktree, parentBranch: parent?.branch),
                                tools: nil, allowedTools: ["mcp__\(Self.serverName)"], additionalDirectories: [],
                                mcpServers: [Self.serverName])
        }
        return HostedLaunch(systemPrompt: Self.mainRole(worktree: worktree, standard: standardModel), tools: nil,
                            allowedTools: ["mcp__\(Self.serverName)"], additionalDirectories: [],
                            mcpServers: [Self.serverName])
    }

    public func decide(_ request: PermissionRequest, sessionId: Int64) -> HostDecision {
        if isProjectChat(sessionId) { return projectChat.decide(request, sessionId: sessionId) }
        // In a repo that is not trusted the CLI asks for every tool of a connection, also for Kestrel's own.
        let own = isDelegated(sessionId) ? Self.delegatedServer : Self.server
        return own.isCalled(by: request) ? Self.ownTool : .ask
    }

    static var ownTool: HostDecision { .answer(.allow(), summary: localized("toegestaan (tool van Kestrel)")) }

    public func resolve(_ request: PermissionRequest, sessionId: Int64) async -> HostDecision {
        isProjectChat(sessionId) ? await projectChat.resolve(request, sessionId: sessionId) : .ask
    }

    public func handleMCP(server: String, message: JSONValue, sessionId: Int64) async -> JSONValue? {
        if isProjectChat(sessionId) { return await projectChat.handleMCP(message: message, sessionId: sessionId) }
        return await (isDelegated(sessionId) ? Self.delegatedServer : Self.server).reply(to: message) { name, arguments in
            await self.call(name, arguments, sessionId: sessionId)
        }
    }

    private func isProjectChat(_ sessionId: Int64) -> Bool {
        sessions?.session(sessionId)?.isProjectChat == true
    }

    private func isDelegated(_ sessionId: Int64) -> Bool {
        guard let session = sessions?.session(sessionId), let worktree = try? database.worktree(id: session.worktreeId) else { return false }
        return worktree.parentWorktreeId != nil
    }

    // MARK: Roles

    /// `standard`: the model of a delegated agent when `delegate` names none.
    static func mainRole(worktree: Worktree, standard: ModelChoice) -> String {
        localized("""
            Je bent een hoofdagent in Kestrel. Je werkt in je eigen git-worktree op branch \(worktree.branch). Commit je \
            werk regelmatig op die branch.
            Heeft het werk grote delen die echt los van elkaar staan, besteed die dan uit met de tool delegate. Een \
            uitbestede agent krijgt een eigen worktree met een branch vanaf je laatste commit; commit dus eerst. Volg je \
            agents met agents, stuur ze een bericht met send_to_agent en stop ze met stop_agent. Kestrel laat je weten \
            als er bij een agent iets gebeurt.
            Verdeel het werk zo dat je agents niet in dezelfde bestanden werken, bijvoorbeeld per module of laag. Wat \
            meer agents nodig hebben (typen, interfaces, hulpfuncties), zet je eerst zelf neer en commit je voordat je \
            uitbesteedt: dan bouwen ze erop voort in plaats van elk een eigen versie te maken. Noem in elke opdracht \
            welke bestaande code de agent moet hergebruiken en aan welke bestanden een andere agent werkt.
            Is een agent klaar, voeg zijn branch dan samen in de jouwe met git merge in je eigen worktree (die moet \
            daarvoor schoon zijn; conflicten los je zelf op) en meld hem dan klaar met finish_agent; Kestrel ruimt zijn \
            worktree en branch op. Maakten twee agents toch hetzelfde, houd dan één versie over.
            Aan het eind komt er één pull request van jouw branch; die maakt de gebruiker in Kestrel.
            """) + "\n" + delegateModelLine(standard) + "\n" + ModelAdvice.guide + "\n" + helpersLine + "\n" + questionsLine
            + "\n" + tasksLine + "\n" + askLine + "\n" + connectionsLine + "\n" + taskListLine
    }

    /// Says that `delegate` takes a model, which one it takes by itself, and how an agent that is stuck goes on with a
    /// heavier one.
    static func delegateModelLine(_ standard: ModelChoice) -> String {
        localized("""
            Geef bij delegate het model mee dat bij de opdracht past; zonder model krijgt de agent \(standard.shortName). \
            Loopt een agent vast of is zijn werk niet goed genoeg, geef dan in send_to_agent een zwaarder model mee: hij \
            gaat dan in hetzelfde gesprek verder op dat model.
            """)
    }

    static func delegatedRole(worktree: Worktree, parentBranch: String?) -> String {
        localized("""
            Je bent een uitbestede agent in Kestrel: een hoofdagent gaf je een deel van zijn werk. Je werkt in je eigen \
            git-worktree op branch \(worktree.branch), afgesplitst van \(parentBranch ?? worktree.baseBranch). Doe de \
            opdracht die je kreeg en commit je werk op je eigen branch; de hoofdagent voegt het daarna samen in de zijne.
            Kijk eerst wat er al is en hergebruik dat: maak geen eigen versie van code die al bestaat. Blijf uit \
            bestanden waarvan de opdracht zegt dat een andere agent eraan werkt. Maak je iets wat ook elders van pas \
            komt, noem het dan in je laatste antwoord: zo ziet de hoofdagent of een andere agent hetzelfde maakte.
            Besteed zelf niets uit en maak geen pull request. Hulpagents (de tool Agent) mag je gebruiken; die werken in \
            jouw worktree.
            """) + "\n" + askLine + "\n" + connectionsLine + "\n" + taskListLine
    }

    /// Asks an agent to keep Claude Code's task list for work of more than a few steps: Kestrel shows how far it is.
    static var taskListLine: String {
        localized("""
            Is het werk meer dan een paar stappen, houd dan je takenlijst bij (TaskCreate en TaskUpdate): Kestrel toont \
            de gebruiker daarmee hoe ver je bent.
            """)
    }

    /// Asks an agent to put a question to the user with `AskUserQuestion`, so it comes as a card with buttons and in
    /// *Voor jou* (Besluiten, *Vragen van Claude*). Without it Claude often asks in its text, where Kestrel cannot
    /// tell that it waits (NOTES, *Vragen met een kaart*).
    static var askLine: String {
        localized("""
            Heb je iets van de gebruiker nodig voordat je verder kunt (een keuze, een akkoord zoals "mag ik \
            committen?", informatie), vraag het dan altijd met de tool AskUserQuestion en nooit in gewone tekst: Kestrel \
            toont dan een kaart met knoppen en meldt dat je wacht. Een vraag in gewone tekst ziet de gebruiker makkelijk \
            over het hoofd. Zet wat de gebruiker moet weten om te kiezen in de vraag en bij de opties. Vraag niet wat je \
            zelf kunt uitzoeken, en sluit een antwoord niet af met een vrijblijvende vraag of je nog iets moet doen.
            """)
    }

    /// Sends an agent that needs a login to Kestrel's button: Claude Code itself says to run `/mcp` in a terminal
    /// (Besluiten, *Koppelingen en inloggen*).
    static var connectionsLine: String {
        localized("""
            Heb je een koppeling nodig (een connector of MCP-server, zoals Jira, GitLab of Gmail) die niet verbonden is of \
            inloggen vraagt, gebruik dan de tool connect: Kestrel toont de gebruiker een knop Inloggen en laat je weten \
            wanneer het zover is. Stuur hem nooit naar de terminal of naar /mcp.
            """)
    }

    /// Asks the main agent to give wide searches and routine work to helper agents on a lighter model, and to keep the
    /// rest (Besluiten, *Hulpagents voor zoekwerk en routine*). Claude Code itself advises against a helper when in
    /// doubt, and a helper without a model runs on its agent's (NOTES, "Wanneer Claude een hulpagent start").
    static var helpersLine: String {
        localized("""
            Twee soorten werk doe je niet zelf, maar geef je aan een hulpagent met de tool Agent, ook als de gebruiker er \
            niet om vraagt. Kijk vóór je aan een taak begint of ze erin zitten:
            - Breed zoekwerk: moet je in meer dan een stuk of tien bestanden kijken en heb je alleen de conclusie nodig, \
            begin dan niet zelf met zoeken, maar start een hulpagent die het uitzoekt en verslag doet.
            - Afgebakend routinewerk dat je makkelijk controleert, zoals een bestand vertalen, of documentatie of tests \
            volgens een bestaand patroon.
            Vul bij elke aanroep voor dit werk het veld model in, ook bij Explore: sonnet, of haiku voor een \
            simpele opzoekvraag. Zonder model draait een hulpagent meestal op dat van jou. Wacht op zijn verslag \
            als je het nodig hebt, en controleer het voordat je erop voortbouwt. De rest doe je wel zelf: taken van \
            een paar stappen, stappen die op elkaar voortbouwen, ontwerp, gedeelde code, rechten en beveiliging. \
            Hulpagents werken in jouw worktree.
            """)
    }

    /// Asks the main agent and the project chat to answer each separate question in a message under a heading of its
    /// own, and to give those that take real searching their own helper agent, in parallel and on Sonnet (Besluiten,
    /// *Losse vragen in één bericht*). Without the wait, Claude may run them in the background and answer before they
    /// are done (NOTES, "Losse vragen").
    static var questionsLine: String {
        localized("""
            Staan er in één bericht twee of meer losse vragen, bepaal dan per vraag wie hem beantwoordt, voordat je begint \
            met zoeken:
            - Een vraag die je in een paar stappen kunt beantwoorden (een bestand lezen, één keer zoeken), beantwoord je zelf.
            - Een vraag die echt uitzoekwerk is (waar iets overal gebeurt, hoe iets door de hele code heen werkt), zoek je \
            niet zelf uit: start daarvoor een eigen hulpagent met de tool Agent, met model op sonnet en run_in_background op \
            false. Zijn er meer van zulke vragen, start hun hulpagents dan allemaal in hetzelfde antwoord, zodat ze tegelijk \
            lopen. Wacht op alle antwoorden voordat je antwoordt. Geef de vraag in het kort als description en de hele vraag \
            als prompt.
            Vragen die op elkaar voortbouwen, houd je bij elkaar. Beantwoord elke vraag onder een eigen kopje, in de volgorde \
            van het bericht.
            """)
    }

    /// The same for separate tasks, for the main agent only: its helper agents share its worktree.
    static var tasksLine: String {
        localized("""
            Losse taken in één bericht verdeel je net zo: kleine doe je zelf, afgebakend routinewerk gaat naar een \
            hulpagent en grote taken besteed je uit met delegate. Hulpagents delen je worktree: taken die dezelfde bestanden veranderen, doe je na elkaar, niet \
            tegelijk.
            """)
    }

    // MARK: Tools

    static let server = MCPToolServer(name: serverName, version: "1", tools: [
        connectTool,
        .init(name: "delegate", description: localized("""
            Besteed een deel van het werk uit aan een nieuwe agent met een eigen worktree en branch, die afsplitst van \
            je laatste commit. Commit eerst: met niet-gecommit werk weigert dit. De agent start meteen, of wacht in de \
            wachtrij als er al genoeg agents lopen.
            """),
              inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": .string(localized("Korte naam, uniek onder je agents, bijv. tests"))],
                    "prompt": ["type": "string", "description": .string(localized("""
                        De opdracht, volledig: de agent weet verder niets van jouw gesprek. Noem ook welke code hij \
                        moet hergebruiken en aan welke bestanden een andere agent werkt
                        """))],
                    "model": ["type": "string", "enum": ModelAdvice.modelValues,
                              "description": .string(localized("Optioneel; anders het model voor uitbestede agents uit Instellingen"))],
                    "effort": ["type": "string", "enum": ModelAdvice.effortValues,
                               "description": .string(localized("Optioneel; anders dezelfde effort als jij"))],
                ],
                "required": ["name", "prompt"],
              ]),
        .init(name: "agents", description: localized("""
            Je agents: per agent naam, branch, status, model, wat hij doet, zijn takenlijst, het laatste antwoord, het \
            aantal gewijzigde bestanden, en hoeveel commits hij voor en achter loopt op jouw branch. Staat er \
            interrupted_by of waiting_for_user, dan is zijn werk nog niet af: voeg het niet samen.
            """), inputSchema: ["type": "object", "properties": [:]]),
        .init(name: "send_to_agent", description: localized("Stuur een bericht naar een van je agents."),
              inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string"],
                    "message": ["type": "string"],
                    "model": ["type": "string", "enum": ModelAdvice.modelValues,
                              "description": .string(localized("Optioneel: laat de agent verdergaan op dit model, bijv. een zwaarder als hij vastloopt; anders blijft zijn model zoals het is"))],
                    "effort": ["type": "string", "enum": ModelAdvice.effortValues,
                               "description": .string(localized("Optioneel; anders blijft zijn effort zoals die is"))],
                ],
                "required": ["name", "message"],
              ]),
        .init(name: "stop_agent", description: localized("Stop een van je agents. Zijn worktree en branch blijven staan."),
              inputSchema: ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]]),
        .init(name: "finish_agent", description: localized("""
            Meld een agent klaar nadat je zijn branch in de jouwe hebt samengevoegd. Kestrel controleert dat zijn branch \
            in de jouwe zit en zijn worktree schoon is, en ruimt dan worktree en branch op.
            """), inputSchema: ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]]),
    ])

    func call(_ name: String, _ arguments: JSONValue, sessionId: Int64) async -> MCPToolServer.ToolResult {
        guard let sessions, let session = sessions.session(sessionId),
              let main = try? database.worktree(id: session.worktreeId),
              let repo = try? database.repo(id: main.repoId) else {
            return .error(localized("Kestrel kent deze sessie niet meer."))
        }
        if name == Self.connectTool.name { return await Self.connect(arguments, sessionId: sessionId, in: sessions) }
        guard main.parentWorktreeId == nil else {
            return .error(localized("Alleen een hoofdagent kan uitbesteden."))
        }
        switch name {
        case "delegate":
            return await delegate(arguments, main: main, repo: repo, sessions: sessions, effort: session.effort)
        case "agents":
            return await list(main: main, repo: repo, sessions: sessions)
        case "send_to_agent", "stop_agent", "finish_agent":
            let wanted = arguments["name"]?.string ?? ""
            guard let agent = child(named: wanted, of: main) else {
                return .error(unknownAgent(wanted, main: main))
            }
            switch name {
            case "send_to_agent":
                let text = (arguments["message"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return .error(localized("Het bericht is leeg.")) }
                guard let session = mainSession(of: agent, in: sessions), let target = session.id else {
                    return .error(localized("\(agent.name) heeft geen sessie meer."))
                }
                let advice: ModelAdvice
                do {
                    advice = try ModelAdvice(arguments)
                } catch {
                    return .error(error.localizedDescription)
                }
                // Before the message, so its answer already comes from that model.
                apply(advice, to: session, of: agent, sessions: sessions)
                // Under a line that says who it is from: to the agent it is otherwise a message like yours, which it
                // also takes in during a turn (Besluiten, *Berichten tijdens een beurt*).
                let sender = main.name.isEmpty ? main.branch : main.name
                sessions.send(MessageSender.fromMainAgent(text, name: sender), to: target, delivery: .duringTurn)
                let model = sessions.session(target)?.model ?? session.model
                return MCPToolServer.ToolResult(session.pause == nil
                    ? model == session.model ? localized("Verstuurd naar \(agent.name).")
                        : localized("Verstuurd naar \(agent.name). Hij gaat verder op \(model.shortName).")
                    : localized("\(agent.name) is gepauzeerd: hij leest je bericht pas als de gebruiker hem laat verdergaan."))
            case "stop_agent":
                for running in sessions.sessions(worktreeId: agent.id!) where running.status != .done {
                    sessions.stop(running.id!, by: .mainAgent)
                }
                return MCPToolServer.ToolResult(localized("\(agent.name) is gestopt. Worktree en branch \(agent.branch) blijven staan."))
            default:
                return await finish(agent, main: main, repo: repo, sessions: sessions)
            }
        default:
            return .error(localized("Onbekende tool: \(name)"))
        }
    }

    /// The model of a delegated agent when `delegate` names none (Instellingen › Agents).
    private var standardModel: ModelChoice {
        ((try? database.settings()) ?? AppSettings()).preferences.delegateModel
    }

    /// Lets one of the main agent's agents go on with another model or effort; its conversation says so.
    private func apply(_ advice: ModelAdvice, to session: Session, of agent: Worktree, sessions: SessionManager) {
        guard let id = session.id else { return }
        if let model = advice.model, model != session.model {
            sessions.setModel(model, for: id)
            sessions.addNotice(localized("Je hoofdagent laat deze agent verdergaan op \(model.shortName)."), worktreeId: agent.id!)
        }
        if let effort = advice.effort, effort != session.effort { sessions.setEffort(effort, for: id) }
    }

    // MARK: connect

    /// Every agent has this tool, also a delegated one, and so has the project chat (Besluiten, *Koppelingen en
    /// inloggen*).
    static let connectTool = MCPToolServer.Tool(name: "connect", description: localized("""
        Vraag de gebruiker in te loggen bij een koppeling (een claude.ai-connector of MCP-server, zoals Jira, GitLab of \
        Gmail) die je nodig hebt maar waarvan je de tools niet hebt. Kestrel toont hem dan een knop Inloggen. Weet je de \
        naam niet, laat name dan weg: je krijgt de koppelingen van deze sessie met hun stand.
        """),
        inputSchema: [
            "type": "object",
            "properties": ["name": ["type": "string", "description": .string(localized("De naam van de koppeling, bijv. Gmail"))]],
        ])

    /// What a delegated agent has: only `connect`.
    static let delegatedServer = MCPToolServer(name: serverName, version: "1", tools: [connectTool])

    static func connect(_ arguments: JSONValue, sessionId: Int64, in sessions: SessionManager?) async -> MCPToolServer.ToolResult {
        guard let sessions, let connections = await sessions.currentConnections(of: sessionId) else {
            return .error(localized("Kestrel kent deze sessie niet meer."))
        }
        guard !connections.isEmpty else {
            return .error(localized("""
                Claude Code heeft hier geen koppelingen. Zeg de gebruiker dat hij er een kan toevoegen in Kestrel, bij \
                Instellingen › Koppelingen.
                """))
        }
        let wanted = arguments["name"]?.string ?? ""
        guard let name = Connection.match(wanted, in: connections.map(\.name)),
              var connection = connections.first(where: { $0.name == name }) else {
            let list = connections.map { "\($0.displayName) (\($0.status.displayName))" }.joined(separator: ", ")
            return wanted.isEmpty ? MCPToolServer.ToolResult(localized("De koppelingen van deze sessie: \(list)."))
                : .error(localized("Er is geen koppeling \(wanted). De koppelingen van deze sessie: \(list)."))
        }
        let shown = connection.displayName
        // A server that did not start may do so now, and it has no login to ask for.
        if connection.status.isBroken {
            if await sessions.reconnect(sessionId, to: name) {
                return MCPToolServer.ToolResult(localized("\(shown) is nu verbonden; zoek zijn tools en gebruik die."))
            }
            connection = await sessions.connections(of: sessionId)?.first { $0.name == name } ?? connection
        }
        switch connection.status {
        case .connected:
            return MCPToolServer.ToolResult(localized("\(shown) is al verbonden; zoek zijn tools en gebruik die."))
        case .disabled:
            return .error(localized("De gebruiker heeft \(shown) uitgezet in Claude Code. Ga verder zonder, of zeg wat er niet lukt."))
        case .failed(let error):
            return .error(localized("""
                \(shown) start niet. Claude Code meldt: \(error ?? localized("onbekende fout")). Inloggen helpt daar niet \
                tegen. Zeg de gebruiker wat er mis is; hij kan de koppeling nakijken in Kestrel, bij Instellingen › \
                Koppelingen.
                """))
        case .needsLogin, .pending:
            sessions.requestLogin(name, for: sessionId)
            return MCPToolServer.ToolResult(localized("""
                Kestrel toont de gebruiker nu een knop om in te loggen bij \(shown). Doe wat je nog zonder die koppeling kunt en \
                rond dan je beurt af. Zodra hij is ingelogd, krijg je een bericht en heb je de tools.
                """))
        }
    }

    // MARK: delegate

    /// `effort`: the main agent's, for when the call names none (spec, Besluiten *Effort*).
    private func delegate(_ arguments: JSONValue, main: Worktree, repo: Repo, sessions: SessionManager,
                          effort mainEffort: EffortLevel?) async -> MCPToolServer.ToolResult {
        let name = (arguments["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = (arguments["prompt"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !prompt.isEmpty else {
            return .error(localized("Geef een naam en een opdracht."))
        }
        if child(named: name, of: main) != nil {
            return .error(localized("Je hebt al een agent \(name). Kies een andere naam, of stuur hem een bericht."))
        }
        let advice: ModelAdvice
        do {
            advice = try ModelAdvice(arguments)
        } catch {
            return .error(error.localizedDescription)
        }
        let model = advice.model ?? standardModel
        let effort = advice.effort ?? mainEffort
        // Only committed work goes along (spec, *Afsplitsen met niet-gecommit werk*).
        do {
            let status = try await git.status(main.url, compareRef: nil)
            guard status.isClean else {
                return .error(status.changedFiles == 1
                    ? localized("Je hebt 1 niet-gecommit bestand. Commit eerst: een uitbestede agent begint bij je laatste commit.")
                    : localized("Je hebt \(status.changedFiles) niet-gecommitte bestanden. Commit eerst: een uitbestede agent begint bij je laatste commit."))
            }
            let branch = try await worktrees.freeBranch(for: name, in: repo, prefix: main.branch + "-")
            var worktree = try await worktrees.create(repo: repo, branch: branch, startPoint: main.branch, fetch: false).worktree
            worktree.parentWorktreeId = main.id
            worktree.name = name
            try database.update(worktree)
            let needsSetup = worktree.setupState == .pending
            let session = try sessions.startSession(worktreeId: worktree.id!, prompt: prompt, model: model, effort: effort,
                                                    held: needsSetup)
            onChange?()
            if needsSetup {
                let setup = runSetup
                Task { @MainActor in
                    await setup(worktree)
                    sessions.release(session.id!)
                    self.onChange?()
                }
            }
            let port = worktree.port.map { localized(", poort \($0)") } ?? ""
            let state = sessions.session(session.id!)?.status == .running && !needsSetup
                ? localized("Hij is begonnen.")
                : needsSetup ? localized("Hij begint na het setup-script.") : localized("Hij wacht in de wachtrij tot er plek is.")
            let level = effort.map { localized(", effort \($0.rawValue)") } ?? ""
            return MCPToolServer.ToolResult(localized("Agent \(name) gemaakt op branch \(branch)\(port), model \(model.shortName)\(level). \(state)"))
        } catch {
            return .error(localized("Uitbesteden lukte niet: \(error.localizedDescription)"))
        }
    }

    // MARK: agents

    private func list(main: Worktree, repo: Repo, sessions: SessionManager) async -> MCPToolServer.ToolResult {
        let children = self.children(of: main)
        guard !children.isEmpty else { return MCPToolServer.ToolResult(localized("Je hebt nog geen agents.")) }
        var rows: [JSONValue] = []
        for agent in children {
            let session = mainSession(of: agent, in: sessions)
            var row: [String: JSONValue] = [
                "name": .string(agent.name), "branch": .string(agent.branch),
                "status": .string(session?.status.rawValue ?? "none"),
            ]
            if let session, let id = session.id {
                row["model"] = .string(session.model.shortName)
                let waiting = Self.waitsFor(session, sessions: sessions)
                if !waiting.isEmpty { row["waiting_for_user"] = .array(waiting.map(JSONValue.string)) }
                if let cutShort = session.cutShort { row["interrupted_by"] = cutShort == .user ? "user" : "you" }
                if let runtime = sessions.runtime(id), runtime.isWorking,
                   let doing = runtime.backgroundActivity ?? runtime.conversation.currentActivity {
                    row["doing"] = .string(doing)
                }
                ProjectAgents.addProgress(id, to: &row, sessions: sessions)
            }
            if let status = try? await git.status(agent.url, compareRef: main.branch) {
                row["changed_files"] = .number(Double(status.changedFiles))
                row["commits_ahead"] = .number(Double(status.ahead))
                row["commits_behind"] = .number(Double(status.behind))
            }
            rows.append(.object(row))
        }
        return MCPToolServer.ToolResult(JSONValue.array(rows).prettyText)
    }

    /// What an agent stands still for until the user acts: its pause, a login, questions, plans and permission.
    private static func waitsFor(_ session: Session, sessions: SessionManager) -> [String] {
        var waits: [(kind: WaitingItem.Kind, detail: String)] = []
        if let pause = session.pause { waits.append((.paused, pause.text)) }
        if let login = session.loginRequest { waits.append((.login, login.displayName)) }
        for request in sessions.openRequests where request.sessionId == session.id { waits.append(WaitingItem.ask(request)) }
        return waits.map { wait in "\(wait.kind.displayName): \(clip(wait.detail, 300))" }
    }

    // MARK: finish_agent

    private func finish(_ agent: Worktree, main: Worktree, repo: Repo, sessions: SessionManager) async -> MCPToolServer.ToolResult {
        let cleanup = AgentCleanup(database: database, sessions: sessions, worktrees: worktrees, git: git)
        let refusal: String
        do {
            switch try await cleanup.retire(agent, into: main.branch, repo: repo) {
            case .removed:
                onChange?()
                return MCPToolServer.ToolResult(localized("\(agent.name) is klaar; worktree en branch \(agent.branch) zijn opgeruimd."))
            case .notMerged:
                refusal = localized("\(agent.branch) zit nog niet in jouw branch. Voeg hem eerst samen met git merge \(agent.branch) in je eigen worktree.")
            case .uncommitted(let count):
                refusal = count == 1
                    ? localized("De worktree van \(agent.name) heeft 1 niet-gecommitte wijziging. Laat hem die committen (send_to_agent), voeg zijn branch opnieuw samen en meld hem dan klaar.")
                    : localized("De worktree van \(agent.name) heeft \(count) niet-gecommitte wijzigingen. Laat hem die committen (send_to_agent), voeg zijn branch opnieuw samen en meld hem dan klaar.")
            }
        } catch {
            refusal = localized("\(agent.name) klaarmelden lukte niet: \(error.localizedDescription)")
        }
        // He stays, with a notice for the user in both conversations (spec, step 4).
        let notice = localized("Kestrel ruimt \(agent.name) nog niet op: \(refusal)")
        sessions.addNotice(notice, worktreeId: main.id!)
        sessions.addNotice(notice, worktreeId: agent.id!)
        onChange?()
        return .error(refusal)
    }

    // MARK: Helpers

    /// The agents of a main agent that are still there, oldest first.
    func children(of main: Worktree) -> [Worktree] {
        ((try? database.worktrees(repoId: main.repoId)) ?? [])
            .filter { $0.parentWorktreeId == main.id && $0.status != .removed }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func child(named name: String, of main: Worktree) -> Worktree? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return children(of: main).first { $0.name.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private func unknownAgent(_ name: String, main: Worktree) -> String {
        let names = children(of: main).map(\.name)
        return names.isEmpty
            ? localized("Je hebt geen agent \(name); je hebt nog geen agents.")
            : localized("Je hebt geen agent \(name). Je agents: \(names.joined(separator: ", ")).")
    }

    /// The session that is the agent: the open one, else the latest.
    private func mainSession(of worktree: Worktree, in sessions: SessionManager) -> Session? {
        let all = sessions.sessions(worktreeId: worktree.id ?? -1).sorted { $0.startedAt < $1.startedAt }
        return all.last { $0.status != .done } ?? all.last
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }
}
