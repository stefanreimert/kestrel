import AppKit
import SwiftUI
import KestrelCore

/// Instellingen › Updates: like a normal app update (Besluiten, *Alleen releases*). The installed version; when there
/// is a newer release its changes and one *Bijwerken*, which builds it and restarts once the agents are done.
struct UpdatesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showClaudeSetup = false

    private var updates: UpdateManager { model.updates }

    var body: some View {
        Form {
            kestrelSection
            ClaudeCodeSection(showSetup: $showClaudeSetup)
            CrashReportsSection()
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 560)
        .task { await model.loadCrashReports() }
        .sheet(isPresented: $showClaudeSetup) { ClaudeSetupSheet().environment(model) }
        .alert("Updates", isPresented: Binding(
            get: { updates.problem != nil },
            set: { if !$0 { updates.problem = nil } }
        )) {
            Button("OK") { updates.problem = nil }
        } message: {
            Text(updates.problem ?? "")
        }
    }

    // MARK: Kestrel

    @ViewBuilder private var kestrelSection: some View {
        Section {
            if let installed = updates.installed {
                LabeledContent("Geïnstalleerde versie") {
                    HStack(spacing: 6) {
                        Text(installed.version.description).fontWeight(.semibold)
                        Text(installedDetail(installed)).foregroundStyle(.secondary)
                    }
                }
                if let update = updates.available {
                    updateView(update)
                } else {
                    upToDateRow
                }
                sourceRow
            } else {
                LabeledContent("Geïnstalleerde versie", value: "Ontwikkelversie")
                Text("Bijwerken kan alleen in de geïnstalleerde app, niet via swift run. Installeer met scripts/install.sh.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Kestrel")
        } footer: {
            Caption("Kestrel zoekt bij het opstarten en daarna elke 6 uur naar een nieuwe release.")
        }
    }

    private var upToDateRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if updates.isChecking { ProgressView().controlSize(.small) }
                Button("Nu controleren") { Task { await updates.check() } }
                    .disabled(updates.isChecking || updates.source == nil || updates.isBusy)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if updates.lastCheck != nil {
                    Text("Je hebt de nieuwste versie")
                } else if updates.isChecking {
                    Text("Controleren…")
                } else {
                    Text("Nog niet gecontroleerd")
                }
                if let check = updates.lastCheck {
                    Text("Laatst gecontroleerd: \(Self.relativeDay(check.checkedAt)) \(check.checkedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = updates.checkError ?? updates.lastCheck?.fetchError {
                    Text("Ophalen mislukt: \(error)")
                        .font(.caption).foregroundStyle(.signalOrange)
                        .lineLimit(3)
                }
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
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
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

    // MARK: A new release

    @ViewBuilder private func updateView(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Kestrel \(update.version.description) is beschikbaar").font(.headline)
            changesView(update)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        phaseView(update)
    }

    @ViewBuilder private func changesView(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(update.changes.enumerated()), id: \.offset) { _, section in
                if update.changes.count > 1 {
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
    }

    @ViewBuilder private func phaseView(_ update: AvailableUpdate) -> some View {
        switch updates.phase {
        case .idle:
            HStack(alignment: .center) {
                Caption("Kestrel bouwt de nieuwe versie en herstart zodra je agents klaar zijn.")
                Spacer()
                Button("Bijwerken") { updates.buildAndInstall() }
                    .buttonStyle(.borderedProminent)
                    .disabled(updates.source == nil)
            }
        case .building:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Bouwen… de eerste keer duurt dit een paar minuten.")
            }
        case .buildFailed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.signalRed)
                Text("Er is niets veranderd; je werkt verder met \(updates.installed?.version.description ?? "deze versie").")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Bouwlog openen") { NSWorkspace.shared.open(updates.buildLogFile) }
                    Spacer()
                    Button("Opnieuw proberen") { updates.buildAndInstall() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .waitingForAgents:
            VStack(alignment: .leading, spacing: 6) {
                Label("Klaar. Kestrel herstart zodra alle agents klaar zijn (nu \(model.sessions?.activeCount ?? 0) bezig).",
                      systemImage: "checkmark.circle.fill")
                Caption("Nu herstarten stopt de sessies netjes; ze gaan na de herstart verder.")
                HStack {
                    Spacer()
                    Button("Later") { updates.cancelWaiting() }
                    Button("Nu herstarten") { updates.swapNow() }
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

/// Everything about Claude Code, in Instellingen › Updates (Besluiten, *Claude Code bijwerken*): the version, the cask,
/// what Homebrew has and *Bijwerken*, then the program, the login and *Koppelen en testen…*. Homebrew does not update it
/// by itself; Kestrel only runs `brew upgrade` when you click.
private struct ClaudeCodeSection: View {
    @Binding var showSetup: Bool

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
            if let other = updates.elsewhere {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(other.version.description).fontWeight(.semibold)
                        Text(verbatim: "cask \(other.cask.rawValue) (\(other.cask.displayName))").foregroundStyle(.secondary)
                    }
                } label: {
                    Text("Ander kanaal")
                    Text("Kestrel wisselt niet zelf van kanaal; dat doe je met Homebrew.")
                }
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
            LabeledContent("Programma") {
                HStack(spacing: 8) {
                    Text(model.claude.executable.map { Format.path($0.path) } ?? String(localized: "niet gevonden"))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Koppelen en testen…") { showSetup = true }
                }
            }
            LabeledContent("Login") {
                switch model.claude.auth?.loggedIn {
                case true?: Text("via claude, Kestrel bewaart niets").foregroundStyle(.secondary)
                case false?: Text("Niet ingelogd").foregroundStyle(.signalOrange)
                case nil: Text("Onbekend").foregroundStyle(.secondary)
                }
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
