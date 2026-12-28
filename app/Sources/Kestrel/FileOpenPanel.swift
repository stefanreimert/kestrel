import Observation
import SwiftUI
import KestrelCore

/// What *Open bestand* found, read once per panel and searched for every query.
@MainActor @Observable
private final class FileSearchResults {
    /// Nil while the folder is read.
    var files: [PickableFile]?
    var matches: [PickableFile] = []
    var failure: String?
}

/// ⌘P (Besluiten, *Open bestand*): finds a file of the worktree on screen, also one git ignores, and shows it in the
/// reading window. Nothing of it goes to Claude.
struct FileOpenPanel: View {
    var folder: URL

    @Environment(AppModel.self) private var model
    @State private var state = QuickPanelState()
    @State private var results = FileSearchResults()

    var body: some View {
        // The key monitor of the panel keeps these.
        let (model, state, results, folder) = (model, state, results, folder)
        QuickPanel(
            state: state,
            prompt: Text("Zoek een bestand"),
            empty: empty,
            scope: Text("bestanden in \(Format.path(folder.path))"),
            items: { results.matches },
            open: { file in
                model.fileSearch = nil
                model.showFile(FileLink(url: folder.appendingPathComponent(file.path)), folder: folder.path)
            },
            close: { model.fileSearch = nil },
            row: { file, selected in
                Image(systemName: "doc")
                    .frame(width: 16)
                    .foregroundStyle(selected ? .white : .secondary)
                Text(file.name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                Group {
                    if !file.folder.isEmpty { Text(file.folder).truncationMode(.head) }
                    if file.isIgnored { Text("genegeerd door git").layoutPriority(1) }
                }
                .font(.callout)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                .lineLimit(1)
            })
        .task { await read() }
        .onChange(of: state.query) { find() }
    }

    private var empty: Text {
        if let failure = results.failure { return Text(verbatim: failure) }
        if results.files == nil { return Text("Bestanden lezen…") }
        return state.query.isEmpty ? Text("Deze map heeft geen bestanden.") : Text("Niets gevonden voor “\(state.query)”.")
    }

    private func read() async {
        guard let git = model.git else { return }
        let folder = folder
        do {
            results.files = try await Task.detached { try await FilePicker.files(in: folder, git: git) }.value
            find()
        } catch {
            results.failure = error.localizedDescription
        }
    }

    private func find() {
        results.matches = FilePicker.search(state.query, in: results.files ?? [])
    }
}
