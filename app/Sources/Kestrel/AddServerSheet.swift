import SwiftUI
import KestrelCore

/// *Server toevoegen…* (Besluiten, *Koppelingen toevoegen en verwijderen*): paste what the maker of an MCP server gives, or
/// fill it in. You see everything it says before it goes to Claude Code, which keeps it.
struct AddServerSheet: View {
    var connections: Connections

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var textProblem: String?
    /// The servers in the text; with more than one you add them one after the other.
    @State private var found: [ServerDraft] = []
    @State private var choice = 0
    @State private var draft = ServerDraft()
    @State private var scope: ServerScope
    @State private var lastAdded: String?
    @State private var isAdding = false
    @State private var error: String?

    init(connections: Connections) {
        self.connections = connections
        _scope = State(initialValue: connections.scope)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            audience
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    paste
                    Divider()
                    fields
                }
                .padding(.trailing, 12)
            }
            // As low as the settings window it would hide most of the fields.
            .frame(minHeight: 400, maxHeight: 560)
            Caption("Voeg alleen een server toe die je vertrouwt: een programma draait met jouw rechten, en Claude leest wat een server teruggeeft.")
            if let error { Problem(error, color: .signalRed) }
            HStack {
                if let lastAdded {
                    Label("\(lastAdded) is toegevoegd", systemImage: "checkmark.circle.fill").foregroundStyle(.signalGreen)
                }
                Spacer()
                if isAdding { ProgressView().controlSize(.small) }
                Button(lastAdded == nil ? "Annuleren" : "Klaar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Toevoegen", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.isComplete || isAdding)
            }
        }
        .padding(20)
        .frame(width: 560)
        // A moment after the last key, so a line you type does not get a remark at every letter.
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { read() }
        }
    }

    // MARK: Parts

    @ViewBuilder private var paste: some View {
        FieldLabel(title: "Plak wat de maker geeft",
                   caption: "Een regel met claude mcp add, JSON, een webadres of het commando dat de server start. Kestrel voert het niet uit, maar vult er de velden mee in.") {
            TextField(text: $text, prompt: Text(verbatim: "claude mcp add …"), axis: .vertical) { Text("Plak wat de maker geeft") }
                .labelsHidden()
                .lineLimit(3...8)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
        }
        if let textProblem { Problem(textProblem) }
        if found.count > 1 {
            Picker("In deze tekst staan \(found.count) servers. Eerst:", selection: Binding(get: { choice }, set: choose)) {
                ForEach(found.indices, id: \.self) { Text(verbatim: found[$0].name).tag($0) }
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var fields: some View {
        HStack(alignment: .top, spacing: 16) {
            FieldLabel(title: "Naam") {
                TextField(text: $draft.name, prompt: Text(verbatim: "playwright")) { Text("Naam") }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            FieldLabel(title: "Soort") {
                Picker("Soort", selection: $draft.kind) {
                    Text("Webadres").tag(ServerDraft.Kind.web)
                    Text("Programma op deze Mac").tag(ServerDraft.Kind.program)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        if !draft.name.isEmpty, let problem = draft.nameProblem { Problem(problem) }
        switch draft.kind {
        case .web:
            FieldLabel(title: "Webadres") {
                TextField(text: $draft.address, prompt: Text(verbatim: "https://example.com/mcp")) { Text("Webadres") }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            if !draft.address.isEmpty, let problem = draft.addressProblem { Problem(problem) }
            if draft.isUnprotected {
                Problem(String(localized: "Dit adres is niet beveiligd (http): anderen op het netwerk kunnen meelezen, ook je sleutel."))
            }
            pairs($draft.headers, title: "Kopregels", add: "Kopregel toevoegen",
                  caption: "Alleen als de maker erom vraagt, bijvoorbeeld Authorization met een sleutel. Vraagt de server een login, dan log je daarna in via je browser.")
        case .program:
            FieldLabel(title: "Commando", caption: "Zoals je het in een terminal zou typen. Claude Code start het zonder shell.") {
                TextField(text: $draft.command, prompt: Text(verbatim: "npx -y @playwright/mcp@latest"), axis: .vertical) { Text("Commando") }
                    .labelsHidden()
                    .lineLimit(1...4)
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
            }
            if !draft.command.isEmpty, let problem = draft.commandProblem { Problem(problem) }
            pairs($draft.variables, title: "Omgevingsvariabelen", add: "Variabele toevoegen",
                  caption: "Alleen als de maker erom vraagt, bijvoorbeeld een sleutel. Met ${NAAM} als waarde neemt Claude Code hem uit je shell.")
        }
        if !draft.rest.isEmpty {
            FieldLabel(title: "Ook uit de tekst", caption: draft.rest["headersHelper"] == nil ? nil
                : "Bij headersHelper staat een commando: dat voert Claude Code uit zodra het met de server verbindt.") {
                ForEach(draft.rest.sorted { $0.key < $1.key }, id: \.key) { setting in
                    Text(verbatim: "\(setting.key): \(setting.value.string ?? setting.value.compactText)")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func pairs(_ list: Binding<[ServerDraft.Pair]>, title: LocalizedStringKey, add: LocalizedStringKey,
                                    caption: LocalizedStringKey) -> some View {
        FieldLabel(title: title, caption: caption) {
            ForEach(list) { $pair in
                HStack(spacing: 8) {
                    TextField("Naam", text: $pair.name).frame(width: 170)
                    TextField("Waarde", text: $pair.value)
                    Button { list.wrappedValue.removeAll { $0.id == pair.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Weghalen")
                        .accessibilityLabel("Weghalen")
                }
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                if pair.isExample { Problem(String(localized: "Vul bij \(pair.name) je eigen waarde in; dit is het voorbeeld van de maker.")) }
            }
            Button(add, systemImage: "plus") { list.wrappedValue.append(.init()) }
                .buttonStyle(.borderless)
        }
        if let problem = draft.pairsProblem { Problem(problem) }
    }

    /// On top, so it is in sight however much there is to fill in.
    private var audience: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("MCP-server toevoegen").font(.headline)
                Spacer()
                Picker("Voor", selection: $scope) {
                    Text("Al je projecten").tag(ServerScope.everywhere)
                    ForEach(model.repos.filter { $0.id != nil }) { Text("Alleen \($0.name)").tag(ServerScope.repo($0.id!)) }
                }
                .fixedSize()
            }
            Caption("Claude Code bewaart hem, dus je hebt hem ook in je terminal. Lopende agents krijgen hem meteen.")
        }
    }

    // MARK: Doing

    private func read() {
        textProblem = nil
        found = []
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            found = try ServerText.read(text)
            choose(0)
        } catch {
            textProblem = error.message
        }
    }

    private func choose(_ index: Int) {
        choice = index
        draft = found[index]
        error = nil
        if draft.isForEverywhere { scope = .everywhere }
    }

    private func add() {
        isAdding = true
        error = nil
        Task {
            defer { isAdding = false }
            do {
                try await connections.add(draft, for: scope)
                if found.count > 1 {
                    lastAdded = draft.name
                    found.remove(at: choice)
                    choose(0)
                } else {
                    dismiss()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// What is not right yet, under its field.
private struct Problem: View {
    var text: String
    var color: Color

    init(_ text: String, color: Color = .signalOrange) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.callout)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
