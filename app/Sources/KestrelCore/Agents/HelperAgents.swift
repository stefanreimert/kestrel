import Foundation

/// One of the helper agents an agent of Kestrel starts with (Besluiten, *Vaste hulpagents*): a subagent of Claude Code
/// with a task of its own and a lighter model, defined with `--agents` (NOTES, "Subagents en modellen" and "Vaste
/// hulpagents").
public struct HelperAgent: Sendable, Equatable {
    /// What the agent calls it by (`subagent_type`).
    public var name: String
    /// What it is for: the agent picks a helper by this.
    public var description: String
    /// Its system prompt.
    public var prompt: String
    /// The tools it has.
    public var tools: [String]
    public var model: ModelChoice

    public init(name: String, description: String, prompt: String, tools: [String], model: ModelChoice) {
        self.name = name
        self.description = description
        self.prompt = prompt
        self.tools = tools
        self.model = model
    }
}

extension ModelChoice {
    /// This model, or `other` when that one is lighter.
    func capped(at other: ModelChoice) -> ModelChoice {
        weight <= other.weight ? self : other
    }
}

extension HelperAgent {
    public static let explorer = "explorer"
    public static let implementer = "implementer"
    public static let testWriter = "test-writer"
    public static let docsWriter = "docs-writer"

    /// The heaviest model a helper runs on: never Opus or Fable (Besluiten, *Model-trap*).
    public static let heaviest = ModelChoice.sonnet

    /// Whether an agent that starts on `model` gets the helpers: on Haiku there is no lighter model to hand work to.
    public static func suits(_ model: ModelChoice) -> Bool {
        model.weight > ModelChoice.haiku.weight
    }

    /// The helpers of an agent on `model`: none of them on a heavier model than the agent itself, or than Sonnet.
    public static func set(for model: ModelChoice) -> [HelperAgent] {
        standard.map { helper in
            var helper = helper
            helper.model = helper.model.capped(at: model).capped(at: heaviest)
            return helper
        }
    }

    /// The four helpers, each on the model its work asks for.
    static var standard: [HelperAgent] {
        let reading = ["Read", "Grep", "Glob"]
        let editing = reading + ["Edit", "Write"]
        return [
            HelperAgent(
                name: explorer,
                description: localized("""
                    Zoekt uit waar iets in de code staat of hoe iets werkt en geeft een korte conclusie terug. Leest \
                    alleen. Voor zoekwerk waarvan je alleen de uitkomst nodig hebt.
                    """),
                prompt: localized("""
                    Je zoekt uit waar iets in de code staat of hoe iets werkt. Je leest alleen: verander geen bestanden \
                    en draai alleen commando's die lezen, zoals git log, git diff en ls. Geef een korte conclusie met de \
                    bestanden en regelnummers waar het staat.
                    """) + "\n" + rules,
                tools: reading + ["Bash"], model: .haiku),
            HelperAgent(
                name: implementer,
                description: localized("""
                    Bouwt één afgebakend stuk volgens een patroon dat al in de code staat, zoals een component, een \
                    endpoint of een migratie naar een bestaand voorbeeld.
                    """),
                prompt: localized("""
                    Je bouwt één afgebakend stuk volgens een patroon dat al in de code staat. Lees eerst het voorbeeld \
                    dat je opdracht noemt en volg het: dezelfde opbouw, namen en stijl. Maak geen eigen versie van code \
                    die al bestaat. Draai de build of de tests die bij je stuk horen.
                    """) + "\n" + rules,
                tools: editing + ["Bash"], model: .sonnet),
            HelperAgent(
                name: testWriter,
                description: localized("Schrijft tests bij code die al bestaat en draait ze."),
                prompt: localized("""
                    Je schrijft tests bij code die al bestaat en draait ze. Volg de tests die er al zijn: dezelfde map, \
                    namen en hulpfuncties. Verander de code zelf niet: faalt een test door een fout in de code, laat de \
                    test dan staan en meld de fout in je verslag.
                    """) + "\n" + rules,
                tools: editing + ["Bash"], model: .sonnet),
            HelperAgent(
                name: docsWriter,
                description: localized("Past documentatie, teksten en commentaar aan."),
                prompt: localized("""
                    Je past documentatie, teksten en commentaar aan. Houd de taal en de stijl van wat er staat. Verander \
                    niets aan wat de code doet.
                    """) + "\n" + rules,
                tools: editing, model: .haiku),
        ]
    }

    /// What every helper is told after its own task: its part only, nothing that lands the work, and a short report.
    static var rules: String {
        localized("""
            Je bent een hulpagent van een agent in Kestrel en werkt in zijn worktree. Doe alleen het deel uit je \
            opdracht: verander niets daarbuiten en begin niet aan ander werk. Commit, merge en push niet en maak geen \
            pull request: dat doet de agent die je startte. Ontbreekt er iets om je deel af te maken, stop dan en zeg \
            wat er ontbreekt. Sluit af met een kort verslag: wat je deed of vond, welke bestanden je veranderde en de \
            uitkomst van de tests als je die draaide.
            """)
    }

    /// The value of `--agents`: one object per helper, by name.
    public static func definitions(_ helpers: [HelperAgent]) -> JSONValue {
        .object(Dictionary(helpers.map { helper in
            (helper.name, JSONValue.object([
                "description": .string(helper.description), "prompt": .string(helper.prompt),
                "tools": .array(helper.tools.map { .string($0) }), "model": .string(helper.model.rawValue),
            ]))
        }) { first, _ in first })
    }
}
