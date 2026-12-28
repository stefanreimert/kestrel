import AppKit
import Observation
import SwiftUI

/// The query and the chosen row; a class, so the key monitor reads what is current.
@MainActor @Observable
final class QuickPanelState {
    var query = ""
    var selected = 0
}

/// The floating panel of ⌘K and ⌘P: a field, a list and a footer. ↑↓ choose, ↩ opens, esc closes.
struct QuickPanel<Item: Identifiable, Row: View>: View {
    var state: QuickPanelState
    var prompt: Text
    /// Shown when there is nothing to choose.
    var empty: Text
    /// What the panel looks in, at the bottom right.
    var scope: Text
    /// Asked again for every key, so it has to read what is current.
    var items: () -> [Item]
    /// A heading above the first item of each section; nil for a list without headings.
    var section: (Item) -> String? = { _ in nil }
    var open: (Item) -> Void
    var close: () -> Void
    @ViewBuilder var row: (Item, Bool) -> Row

    @State private var monitor: Any?
    @FocusState private var focused: Bool

    var body: some View {
        let items = items()
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            VStack(spacing: 0) {
                field
                Divider()
                list(items)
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
        @Bindable var state = state
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Zoeken", text: $state.query, prompt: prompt)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focused)
            KeyCap(text: "esc")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func list(_ items: [Item]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if items.isEmpty {
                        empty
                            .foregroundStyle(.secondary)
                            .padding(14)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if let title = section(item), index == 0 || section(items[index - 1]) != title {
                            Text(title.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                        }
                        line(item, selected: index == state.selected)
                            .id(item.id)
                            .onTapGesture { open(item) }
                            .onHover { if $0 { state.selected = index } }
                    }
                }
                .padding(.top, items.first.map { section($0) == nil } == true ? 6 : 0)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: state.selected) {
                guard items.indices.contains(state.selected) else { return }
                proxy.scrollTo(items[state.selected].id)
            }
        }
    }

    private func line(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            row(item, selected)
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

    private var footer: some View {
        HStack(spacing: 14) {
            Text("↑↓ kiezen")
            Text("↩ openen")
            Spacer()
            scope.lineLimit(1).truncationMode(.middle)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Keys

    /// The arrows, return and escape, before the text field handles them. The monitor goes when the panel does.
    private func installMonitor() {
        removeMonitor()
        let state = state
        let (items, open, close) = (items, open, close)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let shown = items()
            switch event.keyCode {
            case 126: // ↑
                state.selected = max(0, state.selected - 1)
                return nil
            case 125: // ↓
                state.selected = min(max(shown.count - 1, 0), state.selected + 1)
                return nil
            case 36, 76: // return, enter
                if shown.indices.contains(state.selected) {
                    open(shown[state.selected])
                }
                return nil
            case 53: // esc
                close()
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
