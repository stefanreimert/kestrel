import Foundation
import KestrelCore

/// The project chat (Besluiten, *Projectchat*): a conversation per project that only reads the code, and the agents it
/// proposes, which start only with *Starten* on their card. Its messages for agents go only with *Versturen*, and what
/// it does with a connection waits for you, unless you always allow it.
extension AppModel {
    var projectChat: ProjectChat? { agentHost?.projectChat }

    /// The project's chat as it runs now; nil before the first message and after *Nieuw gesprek*.
    func projectChatSession(projectId: Int64) -> Session? {
        projectChat?.session(projectId: projectId)
    }

    /// Sends a message to the project's chat; the first one starts it. False when it did not work.
    @discardableResult
    func sendToProjectChat(_ message: UserMessage, projectId: Int64, model: ModelChoice, effort: EffortLevel?) async -> Bool {
        guard let projectChat else { return false }
        do {
            let session = try await projectChat.send(message, projectId: projectId, model: model, effort: effort)
            updateKeepAwake()
            return session != nil
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// *Nieuw gesprek*.
    func startOverProjectChat(projectId: Int64) {
        projectChat?.startOver(projectId: projectId)
    }

    /// Reads the proposals and messages again, after a new one came in or one changed.
    func reloadProposals() {
        if let all = try? database?.proposals() {
            proposals = Dictionary(all.map { ($0.toolUseId, $0) }) { _, new in new }
        }
        if let all = try? database?.agentMessages() {
            agentMessages = Dictionary(all.map { ($0.toolUseId, $0) }) { _, new in new }
        }
        if let all = try? database?.projectConnections() { projectConnections = all }
        if let all = try? database?.projectRules() { projectRules = all }
    }

    /// *Toestaan voor dit project*, on the card of a connection.
    func allowReading(_ record: PendingRequest) {
        guard let id = record.id else { return }
        do { try projectChat?.allowReading(id) } catch { errorMessage = error.localizedDescription }
        notifier.updateBadge()
    }

    /// *Niet nu* there.
    func refuseReading(_ record: PendingRequest) {
        guard let id = record.id else { return }
        projectChat?.refuseReading(id)
        notifier.updateBadge()
    }

    /// *Altijd toestaan in dit project*, on the card of an action or a web page.
    func allowAlwaysInChat(_ record: PendingRequest) {
        guard let id = record.id else { return }
        do {
            if try projectChat?.allowAlways(id) != true { show(String(localized: "Deze vraag is al beantwoord of vervallen.")) }
        } catch {
            errorMessage = error.localizedDescription
        }
        notifier.updateBadge()
    }

    /// *Intrekken* of what the chat may always do, in the project overview.
    func withdraw(_ rule: ProjectRule) {
        do { try projectChat?.withdraw(rule) } catch { errorMessage = error.localizedDescription }
    }

    /// *Intrekken* in the project overview.
    func withdrawReading(_ allowed: ProjectConnection) {
        do { try projectChat?.withdrawReading(allowed) } catch { errorMessage = error.localizedDescription }
    }

    /// *Versturen*: the message as the user left it on the card. The chat stays in view.
    func sendAgentMessage(_ toolUseId: String, text: String) {
        guard let projectChat else { return }
        guard projectChat.send(toolUseId: toolUseId, text: text) else {
            show(String(localized: "Het bericht is niet verstuurd: het gesprek van deze agent is gesloten."))
            return
        }
        updateKeepAwake()
    }

    /// *Niet versturen*.
    func dismissAgentMessage(_ toolUseId: String) {
        projectChat?.dismissMessage(toolUseId: toolUseId)
    }

    /// *Toch bekijken*.
    func reopenAgentMessage(_ toolUseId: String) {
        projectChat?.reopenMessage(toolUseId: toolUseId)
    }

    /// *Niet nu* on a card.
    func dismissProposal(_ toolUseId: String) {
        projectChat?.dismiss(toolUseId: toolUseId)
    }

    /// *Toch bekijken*: a proposal that was put aside is open again.
    func reopenProposal(_ toolUseId: String) {
        projectChat?.reopen(toolUseId: toolUseId)
    }

    /// *Starten*: a main agent with the proposal as the user left it on the card, as a new agent with that first
    /// message. The chat stays in view; its card then shows the agent.
    func startProposal(_ proposal: AgentProposal, projectId: Int64, model: ModelChoice, effort: EffortLevel?) async {
        guard let projectChat, !startingProposals.contains(proposal.toolUseId),
              let draft = projectChat.draft(for: proposal, projectId: projectId, model: model, effort: effort) else { return }
        startingProposals.insert(proposal.toolUseId)
        defer { startingProposals.remove(proposal.toolUseId) }
        addDraft(draft)
        guard let prepared = await start(draft, message: UserMessage(text: proposal.prompt)) else {
            discard(draft)
            return
        }
        projectChat.started(proposal, worktree: prepared.worktree, as: draft.title)
    }

    /// The agent a card started, in the tree.
    func showAgent(worktreeId: Int64) {
        if let node = workspace.node(worktreeId: worktreeId) {
            reveal(node)
        } else {
            selection = .worktree(worktreeId)
        }
    }
}
