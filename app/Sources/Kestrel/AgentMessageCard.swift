import SwiftUI
import KestrelCore

/// A message for an agent, written in the project chat (Besluiten, *Projectchat stuurt berichten*): open, you can change
/// the text and send it; sent, it shows where it went; put aside, one line.
struct AgentMessageCard: View {
    var message: AgentMessage
    var isLatestOpen: Bool

    var body: some View {
        switch message.state {
        case .open: OpenMessage(message: message, isLatestOpen: isLatestOpen)
        case .sent: SentMessage(message: message)
        case .dismissed: DismissedMessage(message: message)
        }
    }
}

private struct OpenMessage: View {
    var message: AgentMessage
    var isLatestOpen: Bool

    @Environment(AppModel.self) private var model
    @State private var text: String

    init(message: AgentMessage, isLatestOpen: Bool) {
        self.message = message
        self.isLatestOpen = isLatestOpen
        _text = State(initialValue: message.text)
    }

    private var arrival: ProjectChat.Arrival { model.projectChat?.arrival(of: message) ?? .never }
    private var canSend: Bool {
        arrival != .never && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "paperplane").foregroundStyle(Color.accentColor)
                    Text("Bericht aan \(model.agentName(of: message))").font(.headline).lineLimit(1).truncationMode(.tail)
                    Text("gaat pas weg als jij op Versturen klikt").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    AgentLink(message: message)
                }
                TextEditor(text: $text)
                    .font(.callout)
                    .frame(minHeight: 60, maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                    .accessibilityLabel("Bericht")
                Text(arrivalText)
                    .font(.caption)
                    .foregroundStyle(arrival == .never ? Color.signalRed : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Versturen") { model.sendAgentMessage(message.toolUseId, text: text) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSend)
                        .keyboardShortcut(isLatestOpen ? .approve : nil)
                    Button("Niet versturen") { model.dismissAgentMessage(message.toolUseId) }
                    if isLatestOpen, canSend {
                        Text("⌘↩ versturen").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(14)
        }
        .font(.body)
    }

    private var arrivalText: LocalizedStringKey {
        switch arrival {
        case .nextStep: "De agent is bezig en leest dit bij zijn volgende stap."
        case .afterAnswer: "De agent wacht op jouw antwoord op een vraag. Dit leest hij daarna."
        case .afterTurn: "De agent is bezig en leest dit als zijn beurt klaar is."
        case .whenStarted: "De agent staat in de wachtrij en leest dit als hij begint."
        case .newTurn: "De agent begint hiermee een nieuwe beurt."
        case .insteadOfLogin(let connection):
            "De agent vroeg je in te loggen bij \(connection). Verstuur je dit, dan wacht hij daar niet meer op."
        case .afterPause: "De agent is gepauzeerd en leest dit pas als je hem laat verdergaan."
        case .never: "Het gesprek van deze agent is gesloten; het bericht kan niet meer weg."
        }
    }
}

private struct SentMessage: View {
    var message: AgentMessage

    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.signalGreen)
                    Text("Bericht aan \(model.agentName(of: message))").font(.headline).lineLimit(1).truncationMode(.tail)
                    if let decided = message.decidedAt {
                        Text("verstuurd door jou om \(decided.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    AgentLink(message: message)
                }
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .help(message.text)
            }
            .padding(12)
        }
        .font(.body)
    }
}

private struct DismissedMessage: View {
    var message: AgentMessage

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle").foregroundStyle(.secondary)
            Text("Bericht aan \(model.agentName(of: message)): niet verstuurd")
                .foregroundStyle(.secondary)
            Button("Toch bekijken") { model.reopenAgentMessage(message.toolUseId) }
                .buttonStyle(.link)
        }
        .font(.callout)
    }
}

/// *Naar de agent*, while it is there.
private struct AgentLink: View {
    var message: AgentMessage

    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = message.worktreeId {
            Button("Naar de agent") { model.showAgent(worktreeId: id) }
                .controlSize(.small)
                .disabled(model.worktree(id: id) == nil)
        }
    }
}

extension AppModel {
    /// The agent's name now, else the one from when the message was written.
    func agentName(of message: AgentMessage) -> String {
        message.worktreeId.flatMap { workspace.node(worktreeId: $0)?.title } ?? message.agentName
    }
}
