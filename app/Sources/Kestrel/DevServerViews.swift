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
            Text(worktree.isCheckout
                 ? "Claude vond dit startcommando. Deze map is niet vertrouwd, dus bekijk het voordat je het start."
                 : "Claude vond dit startcommando. Deze worktree is niet vertrouwd, dus bekijk het voordat je het start.")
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

/// How the state of a dev server reads and looks; nil when there is none.
extension DevServerWatch.State? {
    var label: String {
        switch self {
        case .starting: String(localized: "start…")
        case .running: String(localized: "draait")
        case .stopped: String(localized: "gestopt")
        case nil: String(localized: "uit")
        }
    }

    var tint: Color {
        switch self {
        case .starting: .signalBlue
        case .running: .signalGreen
        case .stopped, nil: .secondary
        }
    }
}

/// After a while without a server on the port: what may be wrong.
struct DevServerSlowHint: View {
    var port: Int?

    var body: some View {
        if let port {
            Text("Op poort \(String(port)) luistert nog niets. Duurt het te lang, kijk dan in de terminal of het startcommando $PORT gebruikt.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
