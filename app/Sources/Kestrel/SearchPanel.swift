import SwiftUI
import KestrelCore

/// ⌘K (spec, *Zoeken*): finds projects, agents, branches and pull requests, with actions.
struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @State private var state = QuickPanelState()

    var body: some View {
        // The key monitor of the panel keeps these, so they read the model and the query each time.
        let (model, state) = (model, state)
        QuickPanel(
            state: state,
            prompt: Text("Zoek een project, agent, branch of PR"),
            empty: Text("Niets gevonden voor “\(state.query)”."),
            scope: Text("zoekt in agents, projecten, branches en PR’s"),
            items: { model.searchIndex(model.workspace).search(state.query) },
            section: { $0.section.displayName },
            open: { model.open($0) },
            close: { model.showSearch = false },
            row: { result, selected in
                icon(result)
                    .frame(width: 16)
                    .foregroundStyle(selected ? .white : .secondary)
                Text(result.title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                Text(result.detail)
                    .font(.callout)
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            })
    }

    @ViewBuilder private func icon(_ result: SearchResult) -> some View {
        switch result.target {
        case .node:
            if let state = result.state { StateDot(state: state) }
        case .project: Image(systemName: "folder")
        case .action(let action): Image(systemName: Self.symbol(action))
        }
    }

    private static func symbol(_ action: SearchAction) -> String {
        switch action {
        case .showToezicht: "eye"
        case .newProject: "folder.badge.plus"
        case .fetchFromGitHub: "arrow.down.circle"
        case .showInbox: "tray"
        case .showUsage: "chart.bar"
        case .pauseAll: "pause.circle"
        case .newAgent: "plus.bubble"
        }
    }
}

/// "esc", "⌘N": a key as on the keyboard.
struct KeyCap: View {
    var text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor)))
    }
}
