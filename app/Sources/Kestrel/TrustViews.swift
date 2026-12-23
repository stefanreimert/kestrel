import SwiftUI
import KestrelCore

/// What a checkout brings along, grouped per file, with "Bekijk" per file.
struct TrustSummaryList: View {
    var report: TrustReport
    var folder: URL
    var onShow: (FilePreview) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if report.isEmpty {
                Text("Deze repo brengt geen Claude-instellingen, hooks of MCP-servers mee.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.instructionFiles, id: \.self) { file in
                item(file, detail: String(localized: "projectinstructies"))
            }
            ForEach(report.settingsFiles, id: \.self) { file in
                item(file.path, detail: detail(of: file), url: file.url) {
                    ForEach(report.hooks.filter { $0.source == file.label }, id: \.self) { hook in
                        line(hook.matcher.map { "\(hook.event) (\($0)) → \(hook.action)" } ?? "\(hook.event) → \(hook.action)")
                    }
                    ForEach(report.helpers.filter { $0.source == file.label }, id: \.self) { helper in
                        line("\(helper.key) → \(helper.command)")
                    }
                }
            }
            if !report.envKeys.isEmpty {
                note("Omgevingsvariabelen", report.envKeys.joined(separator: ", "))
            }
            if !report.allowRules.isEmpty {
                note("Mag zonder vragen", report.allowRules.joined(separator: ", "))
            }
            if !report.plugins.isEmpty {
                note("Plugins", report.plugins.joined(separator: ", "))
            }
            if !report.mcpServers.isEmpty || report.unreadableFiles.contains(".mcp.json") {
                item(".mcp.json", detail: report.mcpServers.count == 1 ? String(localized: "1 MCP-server") : String(localized: "\(report.mcpServers.count) MCP-servers")) {
                    ForEach(report.mcpServers, id: \.self) { server in
                        switch server.kind {
                        case .command(let command): line("\(server.name) · " + String(localized: "lokaal commando: \(command)"))
                        case .url(let url): line("\(server.name) · \(url)")
                        case .other: line(server.name)
                        }
                    }
                }
            }
            if !report.agents.isEmpty { note("Agents", report.agents.joined(separator: ", ")) }
            if !report.skills.isEmpty { note("Skills", report.skills.joined(separator: ", ")) }
            if !report.commands.isEmpty { note("Commando's", report.commands.joined(separator: ", ")) }
            ForEach(report.unreadableFiles, id: \.self) { file in
                Label("\(file) is geen geldige JSON of heeft een sleutel dubbel. Kestrel kan niet tonen wat Claude Code eruit uitvoert: bekijk het bestand zelf.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.signalOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func detail(of file: TrustReport.SettingsFile) -> String {
        let hooks = report.hooks.filter { $0.source == file.label }.count
        let helpers = report.helpers.filter { $0.source == file.label }.count
        var parts: [String] = []
        if hooks > 0 { parts.append(hooks == 1 ? String(localized: "1 hook") : String(localized: "\(hooks) hooks")) }
        if helpers > 0 { parts.append(helpers == 1 ? String(localized: "1 hulpcommando") : String(localized: "\(helpers) hulpcommando's")) }
        switch file.place {
        case .repo: break
        case .local: parts.append(String(localized: "lokaal"))
        case .mainCheckout: parts.append(String(localized: "lokaal, in de hoofdmap van de repo"))
        }
        return parts.isEmpty ? String(localized: "instellingen") : parts.joined(separator: " · ")
    }

    private func item(_ file: String, detail: String) -> some View {
        item(file, detail: detail) { EmptyView() }
    }

    /// `url`: where the file is, when that is not in `folder`.
    private func item<Lines: View>(_ file: String, detail: String, url: URL? = nil, @ViewBuilder lines: () -> Lines) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(file).font(.system(.callout, design: .monospaced).weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Bekijk") { onShow(FilePreview(url: url ?? folder.appendingPathComponent(file), title: file)) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            lines()
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .padding(.leading, 10)
            .textSelection(.enabled)
    }

    private func note(_ title: LocalizedStringKey, _ value: String) -> some View {
        (Text(title).foregroundStyle(.secondary) + Text(verbatim: ": ").foregroundStyle(.secondary) + Text(value))
            .font(.caption)
            .textSelection(.enabled)
    }
}

/// A moment in which *Vertrouwen* is off after the content of a window changed, so the second click of a double-click
/// does not approve what nobody has seen yet.
@MainActor @Observable final class Settling {
    private(set) var isActive = false

    func begin() {
        isActive = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            isActive = false
        }
    }
}

/// Asks whether to trust a repo as it is in a given folder; used for trusting, and for a changed worktree. It approves
/// the version on screen, or nothing when the folder changed in the meantime. It never withdraws: what you approved
/// before stays approved (Besluiten, *Vertrouwen opnieuw vragen*).
struct TrustReviewSheet: View {
    var request: TrustReviewRequest
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var preview: FilePreview?
    /// The folder changed while the window was open: what it shows since then.
    @State private var change: TrustChangedError?
    @State private var settling = Settling()

    var body: some View {
        let report = change?.changes.first?.report ?? request.report
        let changed = request.repo.isTrusted && !request.repo.hasApproved(report.fingerprint, local: report.localFingerprints)
        VStack(alignment: .leading, spacing: 14) {
            Text("Vertrouw je \(request.repo.name)?").font(.title3.weight(.semibold))
            Text(changed
                ? "Wat de repo meebrengt in \(Format.path(request.folder.path)) is veranderd sinds je hem vertrouwde. Controleer het opnieuw."
                : "Sessies voeren de hooks en MCP-servers uit die de repo meebrengt. Controleer ze voordat je ze toestaat.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let change {
                Label(change.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                TrustSummaryList(report: report, folder: request.folder) { preview = $0 }
                    .padding(12)
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            Text(request.repo.isTrusted
                ? "Niet goedkeuren? Dan starten sessies met deze versie zonder de hooks en MCP-servers van de repo. Je eigen koppelingen werken wel, met een vraag per actie. Wat je eerder goedkeurde, blijft goedgekeurd."
                : "Niet vertrouwen? Dan starten sessies zonder de hooks en MCP-servers van de repo. Je eigen koppelingen werken wel, met een vraag per actie. Je kunt dit later per repo aanpassen.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(request.repo.isTrusted ? "Niet goedkeuren" : "Niet vertrouwen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(request.repo.isTrusted ? "Goedkeuren" : "Vertrouwen") {
                    if let change = model.approve(request.repo, shown: report, in: request.folder) {
                        self.change = change
                        settling.begin()
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(settling.isActive)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .sheet(item: $preview) { FilePreviewSheet(preview: $0) }
    }
}
