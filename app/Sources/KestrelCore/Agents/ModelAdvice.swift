import Foundation

/// The model and effort a tool call names, and what the roles say about choosing them (Besluiten, *Modelkeuze per
/// opdracht*).
struct ModelAdvice: Equatable {
    /// Nil = the call names none.
    var model: ModelChoice?
    var effort: EffortLevel?

    /// Reads `model` and `effort` from a call; an empty value counts as none.
    init(_ arguments: JSONValue) throws {
        if let raw = Self.value(arguments["model"]) {
            guard let choice = ModelChoice(rawValue: raw.lowercased()) else { throw ModelAdviceError.unknownModel(raw) }
            model = choice
        }
        if let raw = Self.value(arguments["effort"]) {
            guard let level = EffortLevel(rawValue: raw.lowercased()) else { throw ModelAdviceError.unknownEffort(raw) }
            effort = level
        }
    }

    private static func value(_ argument: JSONValue?) -> String? {
        guard let text = argument?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static let modelValues: JSONValue = .array(ModelChoice.allCases.map { .string($0.rawValue) })
    static let effortValues: JSONValue = .array(EffortLevel.allCases.map { .string($0.rawValue) })

    /// What each model is for, for the project chat (its proposals) and the main agent (its delegated agents).
    static var guide: String {
        localized("""
            Kies per opdracht het lichtste model dat het werk goed aankan:
            - haiku: eenvoudig werk dat makkelijk te controleren is, zoals een tekst aanpassen of iets hernoemen.
            - sonnet: afgebakend werk met een duidelijke opdracht, zoals een functie volgens een bestaand patroon, tests, \
            documentatie of een fout waarvan de oorzaak bekend is.
            - opus: ontwerp, fouten met een onbekende oorzaak, werk door veel bestanden heen, gedeelde code, rechten en \
            beveiliging.
            - fable: alleen het zwaarste en langste werk; dit model kost het meest.
            Twijfel je tussen twee modellen, kies dan het zwaardere. Noem effort alleen als het werk duidelijk meer of \
            minder denkwerk vraagt dan gewoonlijk.
            """)
    }
}

enum ModelAdviceError: Error, LocalizedError, Equatable {
    case unknownModel(String)
    case unknownEffort(String)

    var errorDescription: String? {
        switch self {
        case .unknownModel(let raw): localized("Onbekend model \(raw); kies fable, opus, sonnet of haiku.")
        case .unknownEffort(let raw): localized("Onbekende effort \(raw); kies low, medium, high, xhigh of max.")
        }
    }
}
