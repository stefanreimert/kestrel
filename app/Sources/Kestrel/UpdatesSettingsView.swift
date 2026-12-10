import AppKit
import SwiftUI
import KestrelCore

/// Instellingen › Updates (Updates.html): installed version, source, channel, the available update with its
/// changes, building and swapping, and putting the previous version back.
struct UpdatesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var restoreCandidate: PreviousApp?

    private var updates: UpdateManager { model.updates }

    var body: some View {
        Form {
            installedSection
            if updates.installed != nil, let update = updates.available {
                availableSection(update)
            }
            if updates.installed != nil {
                previousSection
            }
            ClaudeCodeUpdateSection()
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 560)
        .onAppear { updates.reloadPrevious() }
        .alert("Updates", isPresented: Binding(
            get: { updates.problem != nil },
            set: { if !$0 { updates.problem = nil } }
        )) {
            Button("OK") { updates.problem = nil }
        } message: {
            Text(updates.problem ?? "")
        }
        .confirmationDialog(
            restoreCandidate.map { "Kestrel \($0.app.version.description) terugzetten?" } ?? "",
            isPresented: Binding(get: { restoreCandidate != nil }, set: { if !$0 { restoreCandidate = nil } }),
            titleVisibility: .visible
        ) {
            if let candidate = restoreCandidate {
                Button("Terugzetten en herstarten") { updates.restore(candidate) }
            }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text("Sessies stoppen netjes en gaan na de herstart verder. Je data blijft staan; de huidige versie wordt bewaard.")
        }
    }

    // MARK: Kestrel

    @ViewBuilder private var installedSection: some View {
        Section("Kestrel") {
            if let installed = updates.installed {
                LabeledContent("Geïnstalleerde versie") {
                    HStack(spacing: 6) {
                        Text(installed.version.description).fontWeight(.semibold)
                        Text(installedDetail(installed)).foregroundStyle(.secondary)
                    }
                }
                sourceRow
                Picker("Kanaal", selection: Binding(
                    get: { model.settings.channel },
                    set: { value in model.update { $0.channel = value } }
                )) {
                    ForEach(UpdateChannel.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                checkRow
            } else {
                LabeledContent("Geïnstalleerde versie", value: "Ontwikkelversie")
                Text("Bijwerken kan alleen in de geïnstalleerde app, niet via swift run. Installeer met scripts/install.sh.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sourceRow: some View {
        LabeledContent("Bron") {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    if let source = updates.source {
                        Text(PathFormatting.abbreviate(source.path))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                        Button("Toon in Finder") { model.openInFinder(source) }
                            .buttonStyle(.link)
                    }
                    Button("Wijzig…", action: chooseSource)
                }
                if let problem = updates.sourceProblem {
                    Text(problem).font(.caption).foregroundStyle(.signalOrange)
                }
                if model.settings.sourcePath != nil, updates.installed?.sourcePath != nil {
                    Button("Map van de installatie gebruiken") { model.update { $0.sourcePath = nil } }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private var checkRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if updates.isChecking { ProgressView().controlSize(.small) }
                Button("Nu controleren") { Task { await updates.check() } }
                    .disabled(updates.isChecking || updates.source == nil || updates.isBusy)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatisch controleren")
                Text(checkStatus).font(.caption).foregroundStyle(.secondary)
                if let error = updates.checkError ?? updates.lastCheck?.fetchError {
                    Text("Ophalen mislukt: \(error)")
                        .font(.caption).foregroundStyle(.signalOrange)
                        .lineLimit(3)
                }
            }
        }
    }

    private var checkStatus: String {
        var text = String(localized: "Bij opstarten en daarna elke 6 uur")
        if let check = updates.lastCheck {
            text += " · " + String(localized: "laatst: \(Self.relativeDay(check.checkedAt)) \(check.checkedAt.formatted(date: .omitted, time: .shortened))")
            if check.available == nil { text += " · " + String(localized: "je hebt de nieuwste versie") }
        }
        return text
    }

    // MARK: Available update

    @ViewBuilder private func availableSection(_ update: AvailableUpdate) -> some View {
        Section {
            changesView(update)
            if !updates.isBusy {
                Picker("Wanneer wisselen", selection: Binding(
                    get: { updates.swapMoment }, set: { updates.swapMoment = $0 }
                )) {
                    Text(waitLabel).tag(SwapMoment.whenIdle)
                    Text("Meteen: sessies netjes stoppen en na de herstart hervatten").tag(SwapMoment.now)
                }
                .pickerStyle(.radioGroup)
            }
            phaseView(update)
        } header: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kestrel \(update.version.description) is beschikbaar").font(.headline)
                    Text(update.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let url = update.webURL {
                    Link("Bekijk op GitHub ↗", destination: url).font(.caption)
                }
            }
        }
    }

    @ViewBuilder private func changesView(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Uit CHANGELOG.md").font(.caption).foregroundStyle(.secondary)
            if update.changes.isEmpty {
                Text("Geen wijzigingen beschreven.").foregroundStyle(.secondary)
            }
            ForEach(Array(update.changes.enumerated()), id: \.offset) { _, section in
                if update.changes.count > 1 || section.isUnreleased {
                    Text(section.heading).font(.subheadline).fontWeight(.semibold).padding(.top, 2)
                }
                ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(MarkdownText.inline(item))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waitLabel: String {
        let busy = model.sessions?.activeCount ?? 0
        return busy > 0 ? String(localized: "Zodra alle agents klaar zijn (nu \(busy) bezig)") : String(localized: "Zodra alle agents klaar zijn")
    }

    @ViewBuilder private func phaseView(_ update: AvailableUpdate) -> some View {
        switch updates.phase {
        case .idle:
            buildButton(title: "Bouwen en bijwerken")
        case .buildFailed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.signalRed)
                Text("Er is niets veranderd; je werkt verder met \(updates.installed?.version.description ?? "deze versie").")
                    .font(.caption).foregroundStyle(.secondary)
                logView
                HStack {
                    Button("Bouwlog openen") { NSWorkspace.shared.open(updates.buildLogFile) }
                    Spacer()
                    buildButton(title: "Opnieuw proberen")
                }
            }
        case .building:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Bouwen… de eerste keer duurt dit een paar minuten.")
                }
                logView
            }
        case .waitingForAgents(let app):
            VStack(alignment: .leading, spacing: 6) {
                Label("Kestrel \(app.version.description) is gebouwd.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.signalGreen)
                Text("Wisselen zodra alle agents klaar zijn (nu \(model.sessions?.activeCount ?? 0) bezig).")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Niet wisselen") { updates.cancelWaiting() }
                    Spacer()
                    Button("Nu wisselen") { updates.swapNow() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .swapping:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Wisselen… Kestrel herstart en hervat je sessies.")
            }
        }
    }

    private func buildButton(title: LocalizedStringKey) -> some View {
        HStack(alignment: .center) {
            Text("De nieuwe versie wordt eerst naast de huidige gebouwd; mislukt dat, dan verandert er niets.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(title) { updates.buildAndInstall() }
                .buttonStyle(.borderedProminent)
                .disabled(updates.source == nil)
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(updates.buildLog.suffix(200).enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(6)
            }
            .frame(height: 120)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            .onChange(of: updates.buildLog.count) {
                proxy.scrollTo(min(updates.buildLog.count, 200) - 1, anchor: .bottom)
            }
        }
    }

    // MARK: Previous version

    @ViewBuilder private var previousSection: some View {
        Section("Vorige versie") {
            if let latest = updates.previous.first {
                LabeledContent {
                    HStack {
                        if updates.previous.count > 1 {
                            Menu("Andere…") {
                                ForEach(updates.previous.dropFirst()) { previous in
                                    Button("\(previous.app.version.description)\(previous.app.commit.map { " · \($0)" } ?? "")") {
                                        restoreCandidate = previous
                                    }
                                }
                            }
                            .fixedSize()
                        }
                        Button("Terugzetten…") { restoreCandidate = latest }
                    }
                    .disabled(updates.isBusy)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(latest.app.version.description) is bewaard")
                        Text("Terugzetten herstart de app; je data blijft staan.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Nog geen vorige versie bewaard. Na de eerste update staat de huidige versie hier.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Helpers

    private func installedDetail(_ installed: InstalledApp) -> String {
        var parts: [String] = []
        if let commit = installed.commit { parts.append(commit) }
        if let built = installed.builtAt { parts.append(String(localized: "gebouwd \(built.formatted(.dateTime.day().month(.abbreviated)))")) }
        return parts.joined(separator: " · ")
    }

    private static func relativeDay(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "vandaag") }
        if calendar.isDateInYesterday(date) { return String(localized: "gisteren") }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Kies")
        panel.message = String(localized: "Kies de map met je checkout van Kestrel.")
        if let source = updates.source { panel.directoryURL = source }
        if panel.runModal() == .OK, let url = panel.url {
            model.update { $0.sourcePath = PathFormatting.abbreviate(url.path) }
        }
    }
}

/// Claude Code in Instellingen › Updates (PLAN, fase 10 task 5): the version, the cask, what Homebrew has, and
/// *Bijwerken*. Homebrew does not do it by itself; Kestrel only runs `brew upgrade` when you click.
private struct ClaudeCodeUpdateSection: View {
    @Environment(AppModel.self) private var model

    private var updates: ClaudeCodeUpdates { model.claudeUpdates }

    var body: some View {
        Section {
            LabeledContent("Geïnstalleerde versie") {
                HStack(spacing: 6) {
                    Text(model.claude.version?.description ?? "–").fontWeight(.semibold)
                    if let cask = updates.cask {
                        Text(verbatim: "cask \(cask.rawValue) (\(cask.displayName))").foregroundStyle(.secondary)
                    }
                }
            }
            if let unavailable = updates.unavailable {
                Text(unavailable).font(.callout).foregroundStyle(.secondary)
            } else {
                LabeledContent("Beschikbaar") { availability }
            }
            if updates.phase == .upgrading || !updates.log.isEmpty {
                ScrollView {
                    Text(updates.log.suffix(12).joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 90)
            }
            if case .failed(let message) = updates.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalOrange)
            }
        } header: {
            Text("Claude Code")
        } footer: {
            Text("Homebrew werkt Claude Code niet vanzelf bij. Lopende sessies houden hun versie; nieuwe sessies krijgen de nieuwe. Daarna zie je het welkomstscherm met een testsessie.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: model.claude.executable) { await updates.check(claude: model.claude.executable) }
    }

    @ViewBuilder private var availability: some View {
        HStack(spacing: 8) {
            switch updates.phase {
            case .checking:
                ProgressView().controlSize(.small)
                Text("Homebrew vragen…").foregroundStyle(.secondary)
            case .upgrading:
                ProgressView().controlSize(.small)
                Text("Bijwerken…").foregroundStyle(.secondary)
            default:
                if let release = updates.release, release.canUpdate, let available = release.available {
                    Text(available.description).fontWeight(.semibold)
                    Button("Bijwerken", action: upgrade)
                } else if let release = updates.release {
                    Text(updates.upgradedTo.map { String(localized: "Bijgewerkt naar \($0.description)") }
                         ?? String(localized: "Up-to-date (\(release.available?.description ?? "?"))"))
                        .foregroundStyle(.secondary)
                }
                Button("Controleren") { Task { await updates.check(claude: model.claude.executable) } }
                    .disabled(updates.isBusy)
            }
        }
    }

    private func upgrade() {
        Task {
            guard await updates.upgrade(claude: model.claude.executable) else { return }
            await model.claude.check()
            // A new version: the welcome screen checks it again, with a test session.
            model.decideWelcome()
        }
    }
}
