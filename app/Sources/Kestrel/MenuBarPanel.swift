import AppKit
import SwiftUI
import KestrelCore

/// The menu bar icon (Menubalk.dc.html): a kestrel, with the number of things that wait for you.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = model.workspace.waiting.count
        HStack(spacing: 3) {
            Image(systemName: "bird")
            if waiting > 0 {
                Text(verbatim: "\(waiting)").monospacedDigit()
            }
        }
        .accessibilityLabel(waiting > 0 ? String(localized: "Kestrel, \(waiting) wachten op jou") : String(localized: "Kestrel"))
        .task {
            // The menu bar lives as long as the app: from here the main window can come back after it was closed.
            model.openMainWindow = { openWindow(id: "main") }
        }
    }
}

/// The panel under the menu bar icon (Menubalk.dc.html; PLAN, fase 10 task 1): what waits for you, what is busy,
/// the 5-hour limit, and the main actions.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let workspace = model.workspace
        let summary = model.menuBarSummary(workspace)
        VStack(alignment: .leading, spacing: 0) {
            header(summary)
            if let limit = model.fiveHourLimit { limitBar(limit) }
            if !summary.waiting.isEmpty { waiting(summary) }
            if !summary.busy.isEmpty { busy(summary, workspace: workspace) }
            if summary.waiting.isEmpty, summary.busy.isEmpty {
                Text(model.projects.isEmpty ? "Nog geen projecten." : "Niets bezig en niets voor jou.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 12)
            }
            Divider().padding(.top, 10).padding(.bottom, 4)
            actions
        }
        .padding(.vertical, 8)
        .frame(width: 340)
    }

    private func header(_ summary: MenuBarSummary) -> some View {
        HStack {
            Text(verbatim: "Kestrel").fontWeight(.semibold)
            Spacer()
            Text(headline(summary)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func headline(_ summary: MenuBarSummary) -> String {
        var parts = [String(localized: "\(summary.busyAgents) bezig")]
        if let limit = model.fiveHourLimit { parts.append(String(localized: "5 uur \(Int((limit.fraction * 100).rounded()))%")) }
        if model.pausedByUser > 0 { parts.append(String(localized: "\(model.pausedByUser) gepauzeerd")) }
        return parts.joined(separator: " · ")
    }

    private func limitBar(_ limit: (fraction: Double, resetsAt: Date?)) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text("5-uurslimiet")
                Spacer()
                if let reset = limit.resetsAt {
                    Text("reset \(reset.formatted(date: .omitted, time: .shortened))")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            ProgressView(value: min(max(limit.fraction, 0), 1))
                .progressViewStyle(.linear)
                .tint(limit.fraction >= Double(model.settings.supervision.limitWarnPercent) / 100 ? Color.signalOrange : Color.accentColor)
        }
        .padding(.horizontal, 12)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }

    private func waiting(_ summary: MenuBarSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(String(localized: "Wacht op jou · \(summary.waitingCount)"))
            ForEach(summary.waiting) { item in
                HStack(spacing: 10) {
                    Circle().fill(Color.signalOrange).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Notifier.firstLine(of: item.detail).isEmpty ? item.kind.displayName : Notifier.firstLine(of: item.detail))
                            .font(.callout.weight(.medium)).lineLimit(1)
                        Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if let record = model.canAllowFromMenuBar(item) {
                        Button("Toestaan") {
                            model.answer(record, .allow(), summary: String(localized: "Toegestaan vanuit de menubalk"))
                        }
                        .controlSize(.small)
                        .help(record.request.command ?? record.request.summary)
                    } else {
                        Button("Openen") { model.openWaiting(item) }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            if summary.waitingCount > summary.waiting.count {
                MenuRow(String(localized: "En nog \(summary.waitingCount - summary.waiting.count) in Voor jou…")) {
                    model.openInbox()
                    model.bringMainWindowForward()
                }
            }
        }
    }

    private func busy(_ summary: MenuBarSummary, workspace: Workspace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(String(localized: "Bezig"))
            ForEach(summary.busy) { row in
                Button {
                    if let node = workspace.node(id: row.nodeId) { model.reveal(node) }
                    model.bringMainWindowForward()
                } label: {
                    HStack(spacing: 10) {
                        Circle().fill(Color.signalGreen).frame(width: 7, height: 7)
                        Text(row.title).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(agents(row.agents) + " · " + Money.format(row.costUsd))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuRowStyle())
            }
        }
    }

    private func agents(_ count: Int) -> String {
        count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents")
    }

    @ViewBuilder private var actions: some View {
        if let update = model.updates.available {
            // SPEC, *Hoe de app zichzelf bijwerkt*: a newer Kestrel shows in the menu bar.
            MenuRow(String(localized: "Kestrel \(update.version.description) is beschikbaar…")) { model.showUpdates() }
            Divider().padding(.vertical, 4)
        }
        MenuRow(String(localized: "Kestrel openen"), shortcut: "⌘O") { model.bringMainWindowForward() }
            .keyboardShortcut("o")
        MenuRow(String(localized: "Nieuw doel of feature…"), shortcut: "⌘N") {
            model.bringMainWindowForward()
            model.openNewWork()
        }
        .keyboardShortcut("n")
        .disabled(model.projects.isEmpty)
        if model.pausedByUser > 0 {
            MenuRow(String(localized: "Alles hervatten (\(model.pausedByUser))")) { model.resumeAll() }
        }
        MenuRow(String(localized: "Alle agents pauzeren")) { model.pauseAll() }
            .disabled(model.workspace.busyCount == 0 && (model.sessions?.queue.isEmpty ?? true))
        MenuRow(String(localized: "Kestrel stoppen"), shortcut: "⌘Q") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// A row of the panel that acts like a menu item: highlighted under the mouse.
private struct MenuRow: View {
    var title: String
    var shortcut: String?
    var action: () -> Void

    init(_ title: String, shortcut: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut { Text(verbatim: shortcut).foregroundStyle(.secondary) }
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }
}

private struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlighted(configuration: configuration)
    }

    private struct Highlighted: View {
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? (hovering ? Color.white : Color.primary) : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering && isEnabled ? Color.accentColor : .clear))
                .padding(.horizontal, 4)
                .onHover { hovering = $0 }
        }
    }
}
