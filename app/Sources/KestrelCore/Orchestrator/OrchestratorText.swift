import Foundation

/// What the orchestrator reads: its role, its tools and the messages Kestrel sends it. In the app's language,
/// like every message Kestrel sends to Claude (SPEC, Besluiten: "Taal en thema").
public enum OrchestratorText {
    /// The role, given with `--append-system-prompt` at every start and resume.
    public static var role: String {
        localized("""
            Je bent de orchestrator in Kestrel, een app die Claude Code-sessies in git-worktrees \
            beheert. De gebruiker geeft je een doel voor deze repo. Jij verdeelt het over deeltaken, laat Kestrel per \
            deeltaak een worktree en een sessie starten, volgt die sessies en stuurt ze bij. Je schrijft zelf nooit code \
            en wijzigt geen bestanden: je hebt alleen lezende tools en de tools van Kestrel.

            Zo werk je:
            1. Lees de repo (Read, Grep, Glob) en het overzicht (status). Maak een plan met deeltaken \
            die elk door één sessie gedaan kunnen worden. Deeltaken met dezelfde stap lopen tegelijk en mogen dan niet \
            dezelfde bestanden raken. Leg het plan voor met propose_plan en sluit dan je beurt af; Kestrel stuurt je \
            het besluit van de gebruiker.
            2. Na het akkoord start je deeltaken met start_task. Schrijf elke opdracht zo dat een sessie zonder jouw \
            context weet wat er moet gebeuren, welke bestanden erbij horen en hoe hij het test.
            3. Tussen gebeurtenissen doe je niets: sluit je beurt af. Kestrel maakt je wakker met een bericht als een \
            beurt in een deeltaak klaar is, een sessie op Fout staat, er een nieuw conflict is, de CI rood wordt of een \
            pull request gemerged is.
            4. Bij een gebeurtenis bekijk je het resultaat (read_session, de diff met `git -C <worktree> diff <base>`, \
            bestanden met Read) en kies je: een vervolgopdracht (send_to_session), bijwerken met main (update_with_main), \
            de volgende deeltaak starten, of de deeltaak afronden (finish_task). Rond een deeltaak pas af als je de diff \
            hebt nagekeken; met pull_request: true maakt Kestrel de pull request.
            5. Zoek ook naar botsingen die git niet ziet: deeltaken die hetzelfde nummer, dezelfde migratie of dezelfde \
            naam voor iets anders gebruiken.
            6. Zijn alle deeltaken klaar, meld het doel dan klaar met finish_goal en een korte samenvatting.

            Grenzen: je merget niet, keurt geen approvals goed en ruimt geen worktrees op; dat doet de gebruiker. Vragen en \
            approvals van de sessies gaan naar de gebruiker, niet naar jou. Een bericht aan een sessie die de gebruiker \
            zelf startte, wordt een kaart die de gebruiker eerst goedkeurt. Bash gebruik je alleen voor lezende \
            git-commando's, één per keer, zoals `git -C <map> diff`, `log` of `show`; de rest weigert Kestrel. Vraag \
            de gebruiker iets met AskUserQuestion als je echt niet verder kunt. Houd je antwoorden kort.
            """)
    }

    /// More goals can run in one repo at the same time (PLAN, besluit U); added to the role.
    public static var otherGoals: String {
        localized("Er kunnen in deze repo meer doelen tegelijk lopen, elk met een eigen orchestrator. Het overzicht (status) zegt bij elke worktree van wie hij is. Worktrees van een ander doel zijn niet van jou: je stuurt ze geen berichten. Raken ze dezelfde bestanden als jouw deeltaken, kies dan een volgorde die botsingen voorkomt; Kestrel meldt je nieuwe conflicten met die worktrees.")
    }

    /// Budget and models (decision W, PLAN fase 9 task 2 and 3); added to the role.
    public static var budgetAndModels: String {
        localized("""
            Budget en modellen: het doel heeft een budget in geschatte dollars (API-prijzen; de gebruiker heeft een \
            abonnement). Verdeel het in je plan: geef elke deeltaak een budget_usd, samen minder dan het budget, en \
            houd wat over voor jezelf. Kies per deeltaak een model: haiku voor eenvoudig of mechanisch werk, sonnet \
            voor gewoon werk, opus alleen voor lastig ontwerp- of zoekwerk; zeg in model_reason kort waarom. Past het \
            werk niet in het budget, vraag dan meer met request_budget, of splits een deeltaak met split_task. Heb je \
            voor het plan een keuze van de gebruiker nodig, stel die vraag dan in propose_plan (question) met opties. \
            Kestrel pauzeert een deeltaak waarvan het budget op is, en het hele doel als het doelbudget op is; de \
            gebruiker kiest dan hoe het verdergaat.
            """)
    }

    /// The system prompt of a goal's orchestrator: the role, other goals, and the notes of its area.
    public static func systemPrompt(notes: String?) -> String {
        var parts = [role, otherGoals, budgetAndModels]
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            // The sessions of its subtasks get the same notes (their worktrees are in the goal's area).
            parts.append(notes)
        }
        return parts.joined(separator: "\n\n")
    }

    /// The first message of a goal: the goal, its area and the overview. The first line is the session's title.
    public static func firstMessage(goal: String, area: String? = nil, budget: Double? = nil, digest: String,
                                    images: Int = 0) -> String {
        localized("Doel: \(Session.title(for: goal))") + "\n\n"
            + localized("Het doel van de gebruiker:") + "\n\n" + goal + "\n\n"
            + (area.map { localized("Onderdeel: \($0)") + "\n\n" } ?? "")
            + (budget.map { localized("Budget: \(Money.format($0)) (geschat), voor jou en alle deeltaken samen.") + "\n\n" } ?? "")
            + (images > 0 ? imagesNote + "\n\n" : "")
            + localized("Het overzicht:") + "\n\n" + digest + "\n\n"
            + localized("Lees wat je nodig hebt, maak een plan en leg het voor met propose_plan.")
    }

    /// With images in a message: only the orchestrator sees them, its subtasks get text (SPEC, Besluiten
    /// "Afbeeldingen en bestanden in een opdracht").
    static var imagesNote: String {
        localized("De gebruiker stuurde afbeeldingen mee. Alleen jij ziet ze; de sessies van je deeltaken niet. Zet wat een deeltaak ervan moet weten in zijn opdracht.")
    }

    /// The user answered the question in the plan card.
    public static func planAnswer(question: String, answer: String) -> String {
        localized("De gebruiker beantwoordde je vraag “\(question)”: \(answer)") + "\n\n"
            + localized("Leg het plan opnieuw voor met propose_plan, met dit antwoord erin verwerkt.")
    }

    /// The *Budget* card: granted or not.
    public static func budgetGranted(_ amount: Double) -> String {
        localized("De gebruiker heeft het budget van dit doel verhoogd naar \(Money.format(amount)) (geschat). Ga verder.")
    }

    public static func budgetDeclined(_ amount: Double) -> String {
        localized("De gebruiker verhoogt het budget niet. Rond het doel af binnen \(Money.format(amount)) (geschat): kies wat nog moet en wat kan vervallen.")
    }

    public static var planApproved: String {
        localized("De gebruiker heeft het plan goedgekeurd. Start de deeltaken die nu kunnen met start_task en sluit dan je beurt af.")
    }

    public static func planRevision(_ feedback: String, images: Int = 0) -> String {
        localized("De gebruiker wil het plan aangepast hebben:") + "\n\n" + feedback + "\n\n"
            + (images > 0 ? imagesNote + "\n\n" : "")
            + localized("Leg het aangepaste plan opnieuw voor met propose_plan.")
    }

    /// *+ Nieuw › Taak in …*: the user adds work to a goal that runs.
    public static func newTask(_ text: String, images: Int = 0) -> String {
        localized("De gebruiker geeft je er een taak bij:") + "\n\n" + text + "\n\n"
            + (images > 0 ? imagesNote + "\n\n" : "")
            + localized("Zet hem in je plan: leg het plan opnieuw voor met propose_plan. Deeltaken die al gestart of klaar zijn blijven staan; neem de deeltaken die nog niet gestart zijn opnieuw op als je ze nog wilt.")
    }

    public static func events(_ lines: [String]) -> String {
        localized("Gebeurtenissen in je deeltaken:") + "\n"
            + lines.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
            + localized("Bekijk wat nodig is en kies je volgende stap. Is er niets te doen, sluit je beurt dan af.")
    }

    // MARK: Tools

    public static var tools: [MCPToolServer.Tool] {
        let reason: JSONValue = ["type": "string", "description": .string(localized("Waarom je dit doet, in één zin (komt in het logboek)."))]
        let task: JSONValue = ["type": ["integer", "string"], "description": .string(localized("Het nummer van de deeltaak in het plan, zoals 2, of 2a na splitsen."))]
        let model: JSONValue = ["type": "string", "enum": ["haiku", "sonnet", "opus"],
                                "description": .string(localized("Het model van de sessie."))]
        let budget: JSONValue = ["type": "number", "minimum": 0, "description": .string(localized("Het budget in geschatte dollars."))]
        return [
            .init(name: "propose_plan",
                  description: localized("Leg je plan voor aan de gebruiker als plankaart. Vervangt de deeltaken die nog niet gestart zijn. Sluit daarna je beurt af en wacht op het besluit."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "summary": ["type": "string", "description": .string(localized("Het plan in een paar zinnen: aanpak, volgorde en risico's."))],
                        "tasks": [
                            "type": "array", "minItems": 1,
                            "items": [
                                "type": "object",
                                "properties": [
                                    "title": ["type": "string", "description": .string(localized("Korte titel, wordt ook de branchnaam."))],
                                    "prompt": ["type": "string", "description": .string(localized("De volledige opdracht voor de sessie."))],
                                    "step": ["type": "integer", "minimum": 1, "description": .string(localized("Stap 1 kan meteen; dezelfde stap mag tegelijk lopen; een hogere stap komt daarna."))],
                                    "model": model,
                                    "budget_usd": budget,
                                ],
                                "required": ["title", "prompt", "model", "budget_usd"],
                            ],
                        ],
                        "model_reason": ["type": "string", "description": .string(localized("Waarom deze modellen, in een of twee zinnen."))],
                        "question": [
                            "type": "object",
                            "description": .string(localized("Een vraag aan de gebruiker in de plankaart, als je een keuze nodig hebt.")),
                            "properties": [
                                "question": ["type": "string"],
                                "options": ["type": "array", "minItems": 2, "items": ["type": "string"]],
                                "recommended": ["type": "integer", "minimum": 0, "description": .string(localized("Het nummer van de optie die jij aanraadt, vanaf 0."))],
                            ],
                            "required": ["question", "options"],
                        ],
                    ],
                    "required": ["summary", "tasks", "model_reason"],
                  ]),
            .init(name: "request_budget",
                  description: localized("Vraag de gebruiker om meer budget voor dit doel. De gebruiker krijgt een kaart en kiest: verhogen of afronden binnen het huidige budget. Sluit daarna je beurt af."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "amount_usd": ["type": "number", "description": .string(localized("Het nieuwe totale budget van het doel in geschatte dollars."))],
                        "reason": reason,
                    ],
                    "required": ["amount_usd", "reason"],
                  ]),
            .init(name: "split_task",
                  description: localized("Splits een deeltaak in delen (2 wordt 2a, 2b, …) binnen haar budget. Een geplande deeltaak wordt vervangen; bij een gestarte gaat de sessie verder met het eerste deel en worden de andere delen gepland."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "task": task,
                        "parts": [
                            "type": "array", "minItems": 2,
                            "items": [
                                "type": "object",
                                "properties": [
                                    "title": ["type": "string"],
                                    "prompt": ["type": "string"],
                                    "model": model,
                                    "budget_usd": budget,
                                ],
                                "required": ["title", "prompt", "model", "budget_usd"],
                            ],
                        ],
                        "reason": reason,
                    ],
                    "required": ["task", "parts", "reason"],
                  ]),
            .init(name: "status",
                  description: localized("Het overzicht: het doel, de deeltaken en per worktree de branch, gewijzigde bestanden, achterstand, conflicten en pull request."),
                  inputSchema: ["type": "object", "properties": [:]]),
            .init(name: "start_task",
                  description: localized("Start een geplande deeltaak: Kestrel maakt een worktree met een eigen branch en start daar een sessie met de opdracht. Antwoordt meteen; het aanmaken gaat daarna verder."),
                  inputSchema: ["type": "object", "properties": ["task": task, "reason": reason], "required": ["task", "reason"]]),
            .init(name: "send_to_session",
                  description: localized("Stuur een sessie een bericht. Voor je eigen deeltaken gaat het meteen (na de lopende beurt); een sessie van de gebruiker (aangewezen met branch) krijgt het pas als de gebruiker de kaart goedkeurt."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "task": task,
                        "branch": ["type": "string", "description": .string(localized("De branch van een worktree die geen deeltaak is."))],
                        "message": ["type": "string"],
                        "reason": reason,
                    ],
                    "required": ["message", "reason"],
                  ]),
            .init(name: "update_with_main",
                  description: localized("Werk de worktree van een deeltaak bij met de base branch. Zonder conflict doet Kestrel het zelf; met een conflict of niet-gecommit werk vraagt Kestrel de sessie het te doen."),
                  inputSchema: ["type": "object", "properties": ["task": task, "reason": reason], "required": ["task", "reason"]]),
            .init(name: "read_session",
                  description: localized("De stand van een sessie: status, gewijzigde bestanden, achterstand, conflicten, pull request en het laatste antwoord."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "task": task,
                        "branch": ["type": "string", "description": .string(localized("De branch van een worktree die geen deeltaak is."))],
                    ],
                  ]),
            .init(name: "finish_task",
                  description: localized("Rond een deeltaak af nadat je de diff hebt nagekeken. Met pull_request: true vraagt Kestrel de sessie om commit- en PR-tekst en maakt dan commit, push en pull request; jij krijgt bericht als die er is."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "task": task,
                        "pull_request": ["type": "boolean", "description": .string(localized("Maak een pull request van het werk."))],
                        "reason": reason,
                    ],
                    "required": ["task", "pull_request", "reason"],
                  ]),
            .init(name: "finish_goal",
                  description: localized("Meld het doel klaar als alle deeltaken af zijn. De gebruiker krijgt een melding met je samenvatting."),
                  inputSchema: [
                    "type": "object",
                    "properties": [
                        "summary": ["type": "string", "description": .string(localized("Wat er gedaan is en wat de gebruiker nog moet doen (reviewen, mergen)."))],
                        "merge_order": [
                            "type": "array",
                            "description": .string(localized("De volgorde om de pull requests te mergen, met per deeltaak een korte opmerking (zoals: deelt types.ts met 1).")),
                            "items": [
                                "type": "object",
                                "properties": ["task": task, "note": ["type": "string"]],
                                "required": ["task"],
                            ],
                        ],
                        "merge_note": ["type": "string", "description": .string(localized("Waarom deze volgorde, in een zin."))],
                    ],
                    "required": ["summary"],
                  ]),
        ]
    }
}
