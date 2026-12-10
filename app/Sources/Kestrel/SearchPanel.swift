import AppKit
import Observation
import SwiftUI
import KestrelCore

/// The query and the chosen row; a class, so the key monitor reads what is current.
@MainActor @Observable
private final class SearchState {
    var query = ""
    var selected = 0
}

/// ⌘K (Zoeken.dc.html; PLAN, fase 10 task 2): finds projects, areas, goals, features, branches and pull requests,
/// with actions for the best match. ↑↓ choose, ↩ opens, ⌘↩ shows it on the board, esc closes.
struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @State private var state = SearchState()
    @State private var monitor: Any?
    @FocusState private var focused: Bool

    private var results: [SearchResult] {
        model.searchIndex(model.workspace).search(state.query)
    }

    var body: some View {
        let results = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { model.showSearch = false }
            VStack(spacing: 0) {
                field
                Divider()
                list(results)
                Divider()
                footer
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor)))
            .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
            .frame(maxWidth: 620)
            .padding(.top, 90)
            .padding(.horizontal, 16)
        }
        .onAppear {
            focused = true
            installMonitor()
        }
        .onDisappear(perform: removeMonitor)
        .onChange(of: state.query) { state.selected = 0 }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Zoeken", text: $state.query, prompt: Text("Zoek een doel, feature, onderdeel, branch of PR"))
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focused)
            KeyCap(text: "esc")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func list(_ results: [SearchResult]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if results.isEmpty {
                        Text("Niets gevonden voor “\(state.query)”.")
                            .foregroundStyle(.secondary)
                            .padding(14)
                    }
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        if index == 0 || results[index - 1].section != result.section {
                            Text(result.section.displayName.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                        }
                        row(result, selected: index == state.selected)
                            .id(result.id)
                            .onTapGesture { model.open(result) }
                            .onHover { if $0 { state.selected = index } }
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: state.selected) {
                guard results.indices.contains(state.selected) else { return }
                proxy.scrollTo(results[state.selected].id)
            }
        }
    }

    private func row(_ result: SearchResult, selected: Bool) -> some View {
        HStack(spacing: 10) {
            icon(result)
                .frame(width: 16)
                .foregroundStyle(selected ? .white : .secondary)
            Text(result.title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
            Text(result.detail)
                .font(.callout)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if selected {
                Text("↩ openen").font(.callout)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor : .clear))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func icon(_ result: SearchResult) -> some View {
        switch result.target {
        case .node:
            if result.isGoal {
                Image(systemName: "point.3.connected.trianglepath.dotted")
            } else if let state = result.state {
                StateDot(state: state)
            }
        case .area: Image(systemName: "square.split.2x2")
        case .project: Image(systemName: "folder")
        case .action(let action): Image(systemName: Self.symbol(action))
        }
    }

    private static func symbol(_ action: SearchAction) -> String {
        switch action {
        case .newGoal: "plus"
        case .updateArea: "arrow.triangle.2.circlepath"
        case .askSupervisor, .showToezicht: "eye"
        case .newProject: "folder.badge.plus"
        case .fetchFromGitHub: "arrow.down.circle"
        case .showInbox: "tray"
        case .showUsage: "chart.bar"
        case .pauseAll: "pause.circle"
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text("↑↓ kiezen")
            Text("↩ openen")
            Text("⌘↩ in Bord tonen")
            Spacer()
            Text("zoekt in projecten, doelen, features, branches en PR's")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Keys

    /// The arrows, return and escape, before the text field handles them.
    private func installMonitor() {
        removeMonitor()
        let state = state
        let model = model
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard model.showSearch else { return event }
            let results = model.searchIndex(model.workspace).search(state.query)
            switch event.keyCode {
            case 126: // ↑
                state.selected = max(0, state.selected - 1)
                return nil
            case 125: // ↓
                state.selected = min(max(results.count - 1, 0), state.selected + 1)
                return nil
            case 36, 76: // return, enter
                if results.indices.contains(state.selected) {
                    model.open(results[state.selected], onBoard: event.modifierFlags.contains(.command))
                }
                return nil
            case 53: // esc
                model.showSearch = false
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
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
