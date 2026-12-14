import SwiftUI
import KestrelCore

/// Model and effort of an agent in one menu (Nieuw.html: "Sonnet · high ▾"), for a new agent and in the chat
/// (spec, Besluiten *Effort*).
struct ModelEffortMenu: View {
    var model: ModelChoice
    var effort: EffortLevel?
    var setModel: (ModelChoice) -> Void
    var setEffort: (EffortLevel?) -> Void
    /// What the choice applies to, at the foot of the menu.
    var note: LocalizedStringKey = "Geldt voor deze agent. Agents die hij uitbesteedt krijgen dezelfde effort, tenzij hij een andere kiest."

    var body: some View {
        Menu {
            Section("Model") {
                ForEach(ModelChoice.allCases) { choice in
                    Button { setModel(choice) } label: {
                        let title = "\(choice.shortName) · \(Self.purpose(choice))"
                        if choice == model { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            }
            Section("Effort") {
                Button { setEffort(nil) } label: {
                    let title = String(localized: "Standaard · van Claude Code")
                    if effort == nil { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
                ForEach(EffortLevel.allCases) { level in
                    Button { setEffort(level) } label: {
                        if level == effort { Label(level.rawValue, systemImage: "checkmark") } else { Text(level.rawValue) }
                    }
                }
            }
            Text(note)
        } label: {
            Text(effort.map { "\(model.shortName) · \($0.rawValue)" } ?? model.shortName)
        }
        .fixedSize()
        .help("Model en effort van deze agent")
    }

    static func purpose(_ choice: ModelChoice) -> String {
        switch choice {
        case .fable: String(localized: "het zwaarste en langste werk")
        case .opus: String(localized: "de meeste taken")
        case .sonnet: String(localized: "afgebakende taken")
        case .haiku: String(localized: "snel en licht")
        }
    }
}
