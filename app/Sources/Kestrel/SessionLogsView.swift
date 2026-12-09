import AppKit
import SwiftUI
import KestrelCore

/// Werkruimte · Logs: every stream event of the session in this run, with filters and the raw JSON.
struct SessionLogsView: View {
    var session: Session
    var runtime: SessionRuntime

    @Environment(AppModel.self) private var model
    @State private var filter: LogEntry.Filter = .all
    @State private var search = ""
    @State private var follow = true
    @State private var selection: LogEntry.ID?

    private var entries: [LogEntry] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        return runtime.log.entries.filter { entry in
            filter.matches(entry) && (needle.isEmpty || entry.summary.lowercased().contains(needle)
                                      || entry.kind.displayName.contains(needle))
        }
    }

    private var selected: LogEntry? {
        selection.flatMap { id in runtime.log.entries.first { $0.id == id } }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar.padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
                list
            }
            Divider()
            sidePanel.frame(width: 270)
        }
    }

    /// One row when it fits (Logs.html), otherwise the search field and Live volgen go on a second row.
    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                filters
                Spacer(minLength: 0)
                searchField.frame(width: 200)
                followToggle
            }
            VStack(alignment: .leading, spacing: 8) {
                filters
                HStack(spacing: 12) {
                    searchField.frame(minWidth: 120, maxWidth: 240)
                    Spacer(minLength: 0)
                    followToggle
                }
            }
        }
    }

    private var filters: some View {
        CompactSegments(options: LogEntry.Filter.allCases, selection: $filter) { $0.displayName }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Filter")
    }

    private var searchField: some View {
        TextField("Zoek in logs…", text: $search).textFieldStyle(.roundedBorder)
    }

    private var followToggle: some View {
        Toggle("Live volgen", isOn: $follow).toggleStyle(.checkbox).fixedSize()
    }

    private var list: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                if runtime.log.entries.isEmpty {
                    Text("Nog geen events in deze run van de app. Het volledige gesprek staat in het transcript.")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.time.formatted(.dateTime.hour().minute().second()))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 62, alignment: .leading)
                        Text(entry.kind.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(color(entry))
                            .frame(width: 78, alignment: .leading)
                        Text(entry.summary)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .tag(entry.id)
                    .id(entry.id)
                }
            }
            .listStyle(.inset)
            .onChange(of: runtime.log.entries.last?.id) {
                guard follow, let last = entries.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
            .onAppear {
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func color(_ entry: LogEntry) -> Color {
        if entry.isError { return .signalRed }
        switch entry.kind {
        case .user: return .accentColor
        case .claude: return .signalOrange
        case .tool: return .signalPurple
        case .permission: return .signalOrange
        case .result: return .signalGreen
        case .retry: return .yellow
        case .error: return .signalRed
        case .system, .control: return .secondary
        }
    }

    private var sidePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    PanelHeading(title: "Geselecteerd event")
                    if let selected {
                        Text("\(selected.kind.displayName) · \(selected.time.formatted(.dateTime.hour().minute().second()))")
                            .font(.callout).foregroundStyle(.secondary)
                        CodeBox(text: selected.json?.prettyText ?? selected.summary)
                    } else {
                        Text("Kies een regel om de JSON te zien.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    PanelHeading(title: "Transcript")
                    Text("Claude Code bewaart het volledige gesprek als .jsonl. Kestrel leest het alleen.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Toon in Finder") { model.revealTranscript(session) }
                        Button("Exporteer…", action: export)
                    }
                    .disabled(!session.cliStarted)
                }
            }
            .padding(20)
        }
    }

    private func export() {
        guard let source = model.sessions?.transcriptURL(for: session) else {
            model.show(String(localized: "Claude Code heeft voor deze sessie nog geen transcript."))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(BranchName.suggest(from: session.title, prefix: "")).jsonl"
        panel.allowedContentTypes = [.init(filenameExtension: "jsonl") ?? .plainText]
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
