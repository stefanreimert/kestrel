import SwiftUI
import KestrelCore

/// What *Verwijderen…* of an agent asks to confirm, read from git just before the confirmation shows.
struct AgentRemovalRequest: Identifiable {
    var worktree: Worktree
    /// The agent's name, as the tree shows it.
    var title: String
    /// False for a worktree that never had a session.
    var hasAgent: Bool
    var removal: AgentCleanup.Removal

    var id: Int64 { worktree.id ?? -1 }
}

extension View {
    /// The confirmations of *Verwijderen…* (Besluiten, *Agent verwijderen*): one for a clean worktree; with
    /// uncommitted changes a second one before they go too.
    func agentRemoval(_ request: Binding<AgentRemovalRequest?>) -> some View {
        modifier(AgentRemovalConfirmation(request: request))
    }
}

private struct AgentRemovalConfirmation: ViewModifier {
    @Binding var request: AgentRemovalRequest?

    @Environment(AppModel.self) private var model
    @State private var discard: AgentRemovalRequest?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                request.map(Self.title) ?? "",
                isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                presenting: request
            ) { request in
                if request.removal.uncommitted == 0 {
                    Button("Verwijderen", role: .destructive) { Task { await model.removeAgent(request.worktree) } }
                } else {
                    // Once this dialog has closed, or the second one does not show.
                    Button("Toch weggooien…", role: .destructive) { Task { discard = request } }
                }
                Button("Annuleren", role: .cancel) {}
            } message: { request in
                Text(Self.message(request))
            }
            .confirmationDialog(
                discard.map { String(localized: "Wijzigingen in \($0.worktree.branch) weggooien?") } ?? "",
                isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                presenting: discard
            ) { request in
                Button("Weggooien", role: .destructive) {
                    Task { await model.removeAgent(request.worktree, discardingChanges: true) }
                }
                Button("Annuleren", role: .cancel) {}
            } message: { request in
                Text(Self.discardMessage(request))
            }
    }

    static func title(_ request: AgentRemovalRequest) -> String {
        request.hasAgent ? String(localized: "\(request.title) verwijderen?")
            : String(localized: "Worktree \(request.worktree.branch) verwijderen?")
    }

    /// "De agent wordt gearchiveerd … De map … en de branch … worden verwijderd. 2 commits …"
    static func message(_ request: AgentRemovalRequest) -> String {
        let worktree = request.worktree
        var parts: [String] = []
        if request.hasAgent {
            parts.append(String(localized: "De agent wordt gearchiveerd en verdwijnt uit de zijbalk."))
        }
        parts.append(String(localized: "De map \(Format.path(worktree.path)) en de branch \(worktree.branch) worden verwijderd."))
        parts.append(Format.lostCommits(request.removal.lostCommits))
        switch (request.removal.uncommitted, request.removal.isLeftover) {
        case (0, _): break
        case (1, false): parts.append(String(localized: "Er is ook 1 niet-gecommitte wijziging. Die gooit Kestrel pas weg na nog een bevestiging."))
        case (let count, false): parts.append(String(localized: "Er zijn ook \(count) niet-gecommitte wijzigingen. Die gooit Kestrel pas weg na nog een bevestiging."))
        // A removal that failed halfway: git no longer knows the folder, so it cannot say what the files are.
        case (1, true): parts.append(String(localized: "Git kent de map niet meer als worktree, maar er staat nog 1 bestand in. Dat gooit Kestrel pas weg na nog een bevestiging."))
        case (let count, true): parts.append(String(localized: "Git kent de map niet meer als worktree, maar er staan nog \(count) bestanden in. Die gooit Kestrel pas weg na nog een bevestiging."))
        }
        return parts.joined(separator: " ")
    }

    /// The second confirmation: the uncommitted changes go as well, for good.
    static func discardMessage(_ request: AgentRemovalRequest) -> String {
        let count = request.removal.uncommitted
        let changes: String
        if request.removal.isLeftover {
            changes = count == 1 ? String(localized: "1 bestand in de map gaat verloren, met de map en de branch.")
                : String(localized: "\(count) bestanden in de map gaan verloren, met de map en de branch.")
        } else {
            changes = count == 1 ? String(localized: "1 niet-gecommitte wijziging gaat verloren, met de worktree en de branch.")
                : String(localized: "\(count) niet-gecommitte wijzigingen gaan verloren, met de worktree en de branch.")
        }
        return [changes, Format.lostCommits(request.removal.lostCommits), String(localized: "Dit kun je niet ongedaan maken.")]
            .joined(separator: " ")
    }
}
