import AppKit
import SwiftUI
import KestrelCore

/// *Kestrel is de vorige keer onverwacht gestopt*, above the detail until you close it (Besluiten, *Crashrapporten*).
struct CrashStrip: View {
    var report: CrashReport

    @Environment(AppModel.self) private var model

    var body: some View {
        Banner(style: .warning, text: "Kestrel is de vorige keer onverwacht gestopt.") {
            Button("Bekijken") { model.showCrash(report) }
            Button {
                model.crashNotice = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Sluiten")
            .help("Sluiten; het rapport blijft staan in Instellingen › Updates")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// One crash: what went wrong and where, and what you can do with it. Kestrel itself sends nothing.
struct CrashReportSheet: View {
    var report: CrashReport

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var repository: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kestrel is onverwacht gestopt").font(.headline)
                Text("Dit komt uit het crashrapport van macOS. Kestrel verstuurt het nergens heen; jij kiest wat ermee gebeurt.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            facts
            FieldLabel(title: "Functies, de laatste bovenaan") { stack }
            actions
        }
        .padding(20)
        .frame(width: 680)
        .fitsInParentWindow()
        .task { repository = await model.updates.repositoryURL() }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 6) {
            KeyValueRow(label: "Tijdstip", value: report.date.formatted(date: .abbreviated, time: .shortened))
            KeyValueRow(label: "Versie", value: report.versionAndBuild)
            if !report.kind.isEmpty { KeyValueRow(label: "Fout", value: report.kind) }
            if let message = report.message { KeyValueRow(label: "Melding", value: message) }
        }
    }

    /// One text, so you can select all of it. Kestrel's own functions stand out, with their file and line in front;
    /// the others have the part of macOS they belong to there.
    private var stack: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(stackText)
                .font(.system(.caption, design: .monospaced))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize()
                .padding(10)
        }
        .frame(minHeight: 120, idealHeight: 260)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var stackText: AttributedString {
        let places = report.frames.map { $0.isOwn ? $0.location ?? $0.image : $0.image }
        let width = places.map(\.count).max() ?? 0
        var text = AttributedString()
        for (index, (frame, place)) in zip(report.frames, places).enumerated() {
            var line = AttributedString(
                (index > 0 ? "\n" : "") + place.padding(toLength: width + 2, withPad: " ", startingAt: 0) + frame.symbol)
            line.foregroundColor = frame.isOwn ? .primary : .secondary
            if frame.isOwn { line.inlinePresentationIntent = .stronglyEmphasized }
            text += line
        }
        return text
    }

    @ViewBuilder private var actions: some View {
        let repo = model.kestrelRepo(repository: repository)
        if repository != nil {
            Text("*Melden op GitHub…* opent een ingevuld issue in je browser, met alleen de versies, de soort fout en de functies. Het staat er pas als je het daar verstuurt.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Toon in Finder") { NSWorkspace.shared.activateFileViewerSelecting([report.file]) }
            if let repository {
                Button("Melden op GitHub…") {
                    if let url = report.issueURL(repository: repository) { NSWorkspace.shared.open(url) }
                }
            }
            Spacer()
            Button("Sluiten") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if let repo {
                Button("Laat een agent het oplossen") {
                    // First this sheet away: the new agent, or why it did not start, shows in the window below it.
                    dismiss()
                    Task { await model.startCrashAgent(report, in: repo) }
                }
                .keyboardShortcut(.defaultAction)
                .help("Start een hoofdagent in \(repo.name) met dit rapport als eerste bericht")
            }
        }
    }
}

/// Instellingen › Updates: the last crashes, only when there are any.
struct CrashReportsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.crashReports.isEmpty {
            Section {
                ForEach(model.crashReports) { report in
                    LabeledContent {
                        Button("Bekijken") { model.showCrash(report) }
                    } label: {
                        Text(report.date.formatted(date: .abbreviated, time: .shortened))
                        Text(verbatim: [report.version, report.reason ?? report.type].compactMap(\.self).joined(separator: " · "))
                    }
                }
            } header: {
                Text("Crashrapporten")
            }
        }
    }
}
