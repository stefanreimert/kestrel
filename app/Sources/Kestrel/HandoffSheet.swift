import SwiftUI
import KestrelCore

/// *Fris verder met overdracht…* (Besluiten, *Schone sessie*): the agent writes a handover, you change it and add the
/// next step, and *Starten* gives the agent a new session in the same worktree with it. The old session is archived.
struct HandoffSheet: View {
    var session: Session

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var handover = ""
    @State private var next = ""
    @State private var starting = false

    private var worktreeId: Int64 { session.worktreeId }
    private var state: Handoffs.State? { model.handoffs?.state(worktreeId: worktreeId) }
    private var isReady: Bool {
        if case .ready? = state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fris verder met overdracht · \(session.title)").font(.headline).lineLimit(1)
                Text("Een nieuwe sessie in deze worktree begint met deze overdracht, zonder de rest van het gesprek. De wijzigingen blijven staan; de huidige sessie gaat naar het archief.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            middle
            footer
        }
        .padding(20)
        .frame(width: 640)
        .fitsInParentWindow()
        .onAppear { model.handoffs?.request(worktreeId: worktreeId) }
        .onChange(of: state, initial: true) {
            if case .ready(let text)? = state, handover.isEmpty { handover = text }
        }
    }

    @ViewBuilder private var middle: some View {
        switch state {
        case .waiting?, nil:
            progress(String(localized: "Wacht tot Claude klaar is met deze beurt…"))
        case .writing?:
            progress(String(localized: "Claude schrijft de overdracht…"))
        case .failed(let reason)?:
            Banner(style: .warning, text: reason) {
                Button("Opnieuw") { model.handoffs?.request(worktreeId: worktreeId) }
            }
        case .ready?:
            VStack(alignment: .leading, spacing: 12) {
                FieldLabel(title: "Overdracht") {
                    editor($handover, height: 260)
                }
                FieldLabel(title: "Volgende stap") {
                    TextField("Leeg: verder met wat nog moet", text: $next, axis: .vertical)
                        .lineLimit(2...5)
                }
                Text("Kestrel zet er zelf branch, commits, niet-gecommitte bestanden, PR, open taken en uitbestede agents onder.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // Its agents woke it in the meantime, say: the handover does not know what it does now.
                if session.id.flatMap({ model.sessions?.runtime($0) })?.isWorking == true {
                    Banner(style: .warning, text: "De agent is weer bezig. Starten breekt die beurt af.") { EmptyView() }
                }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
    }

    private func editor(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(.callout, design: .monospaced))
            .frame(minHeight: 120, idealHeight: height)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Annuleren") {
                model.handoffs?.cancel(worktreeId: worktreeId)
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button(starting ? String(localized: "Bezig…") : String(localized: "Starten"), action: start)
                .keyboardShortcut(.defaultAction)
                .disabled(!isReady || starting || handover.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func start() {
        starting = true
        Task {
            if await model.startFromHandoff(worktreeId: worktreeId, handover: handover, next: next) {
                dismiss()
            } else {
                starting = false
            }
        }
    }
}
