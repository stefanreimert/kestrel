import AppKit
import SwiftUI
import KestrelCore

/// An MCP server asks the user something in the middle of an action (Besluiten, *Vraag van een MCP-server*): a form with
/// the fields of the server, or a web page to visit. It says who asks, and the answer goes only there.
struct ServerQuestionCard: View {
    var record: PendingRequest
    var question: ServerQuestion

    @Environment(\.isPrimaryRequest) private var isPrimary
    @Environment(AppModel.self) private var model
    @State private var form: ServerForm
    /// The page went to the browser: *Klaar, ga verder* is now the likely next click.
    @State private var isOpened = false

    init(record: PendingRequest, question: ServerQuestion) {
        self.record = record
        self.question = question
        _form = State(initialValue: ServerForm(question))
    }

    private var name: String { record.request.place }

    var body: some View {
        RequestFrame(title: "Een vraag van \(name)", subtitle: "· wacht \(Format.age(since: record.createdAt))") {
            // Plain text: what a server writes does not become a link.
            Text(verbatim: question.message)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let address = question.address {
                page(address)
            } else {
                ForEach($form.items) { $item in
                    ServerFieldView(item: $item) { if form.isComplete { send() } }
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if !form.items.isEmpty {
                        Caption("Je antwoord gaat naar \(name). Vul hier geen wachtwoorden in.")
                    }
                    Spacer(minLength: 0)
                    refuse
                    Button(action: send) {
                        ShortcutLabel(title: form.items.isEmpty ? "Akkoord" : "Versturen")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(isPrimary ? .approve : nil)
                    .disabled(!form.isComplete)
                }
                .padding(.top, 2)
            }
        }
    }

    private var refuse: some View {
        Button("Niet beantwoorden") { model.answer(record, .decline) }
            .help("\(name) krijgt te horen dat je niet antwoordt; Claude gaat daarna verder")
    }

    @ViewBuilder private func page(_ address: String) -> some View {
        CodeBox(text: address)
        if let page = question.page {
            Text("Dit doe je in je browser, op \(page.host() ?? address). Kom daarna hier terug.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label("Kestrel opent dit adres niet: het is geen beveiligde webpagina (https).", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.signalOrange)
        }
        FlowLayout(spacing: 8) {
            // The same order once the page is open, so a second click does not land on another button.
            if let page = question.page {
                if isOpened {
                    Button("Opnieuw openen") { open(page) }
                    Button { model.answer(record, .accept(nil)) } label: { ShortcutLabel(title: "Klaar, ga verder") }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(isPrimary ? .approve : nil)
                } else {
                    Button { open(page) } label: { ShortcutLabel(title: "Openen in browser") }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(isPrimary ? .approve : nil)
                    Button("Klaar, ga verder") { model.answer(record, .accept(nil)) }
                }
            }
            refuse
        }
    }

    private func open(_ page: URL) {
        NSWorkspace.shared.open(page)
        isOpened = true
    }

    private func send() {
        model.answer(record, .accept(form.content))
    }
}

/// One field of the form, with what the server says about it and what is not right yet.
private struct ServerFieldView: View {
    @Binding var item: ServerForm.Item
    var onSubmit: () -> Void

    private var field: ServerQuestion.Field { item.field }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if field.kind != .yesNo {
                Text(verbatim: field.title).font(.callout.weight(.semibold))
                    + (field.isRequired ? Text(verbatim: "") : Text(verbatim: " ") + Text("(optioneel)").font(.callout).foregroundStyle(.secondary))
            }
            control
            if let details = field.details {
                Text(verbatim: details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = item.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.signalRed)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .yesNo:
            Toggle(isOn: $item.isOn) { Text(verbatim: field.title) }
        case .choice where field.options.count <= 5:
            // Without *Geen keuze* when an answer is required: if that row left after a choice, all below it would move.
            picker(hasNone: !field.isRequired).pickerStyle(.radioGroup)
        case .choice:
            picker(hasNone: !field.isRequired || item.chosen.isEmpty).pickerStyle(.menu).fixedSize()
        case .choices:
            ForEach(field.options) { option in
                Toggle(isOn: Binding(
                    get: { item.chosen.contains(option.value) },
                    set: { if $0 { item.chosen.insert(option.value) } else { item.chosen.remove(option.value) } })) {
                        Text(verbatim: option.label)
                    }
            }
        case .text, .email, .link, .day, .moment, .number:
            TextField(text: $item.text, prompt: example.map { Text(verbatim: $0) }) { Text(verbatim: field.title) }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: isShort ? 220 : 460)
                .onSubmit(onSubmit)
        }
    }

    private func picker(hasNone: Bool) -> some View {
        Picker(selection: Binding(get: { item.chosen.first }, set: { item.chosen = Set([$0].compactMap { $0 }) })) {
            if hasNone { Text("Geen keuze").tag(String?.none) }
            ForEach(field.options) { Text(verbatim: $0.label).tag(String?.some($0.value)) }
        } label: {
            Text(verbatim: field.title)
        }
        .labelsHidden()
    }

    private var isShort: Bool {
        switch field.kind {
        case .day, .moment, .number: true
        default: false
        }
    }

    /// What a value looks like, in an empty field.
    private var example: String? {
        switch field.kind {
        case .email: "naam@example.com"
        case .link: "https://"
        case .day: "2026-12-24"
        case .moment: "2026-12-24 09:30"
        default: nil
        }
    }
}
