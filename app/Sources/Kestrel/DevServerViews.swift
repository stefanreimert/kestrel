import KestrelCore
import SwiftUI

/// The command Claude found in a worktree that is not trusted: it runs, and the repo keeps it, only after *Starten*
/// (Besluiten, *Dev-server per worktree*). Always the whole command, never cut off.
struct DevCommandConfirmation: View {
    var command: String
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Claude vond dit startcommando. Deze worktree is niet vertrouwd, dus bekijk het voordat je het start.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.signalOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 6) {
                Button("Starten") { model.confirmDevServer(worktree, command: command) }
                Button("Annuleren") { model.cancelDevServer(worktree) }
            }
            .controlSize(.small)
        }
    }
}
