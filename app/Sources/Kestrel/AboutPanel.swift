import AppKit
import KestrelCore

/// Kestrel › Over Kestrel: the standard About panel. Its version line shows the commit; the credits say what Kestrel
/// is, where this copy was built from, which Claude Code it runs, link to the repository, and name the license and
/// that Kestrel isn't Anthropic's. The copyright line comes from Info.plist (`scripts/bundle.sh`).
@MainActor
enum AboutPanel {
    static func show(_ model: AppModel) {
        Task {
            let repository = await model.updates.repositoryURL()
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel(options: options(model, repository: repository))
        }
    }

    private static func options(_ model: AppModel, repository: URL?) -> [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits(model, repository: repository)]
        // "Versie 0.13.1 (cb4a11f)" instead of the build number.
        if let commit = model.updates.installed?.commit { options[.version] = commit }
        return options
    }

    private static func credits(_ model: AppModel, repository: URL?) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 6
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let primary: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        let secondary = primary.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }

        let text = NSMutableAttributedString()
        func paragraph(_ parts: [NSAttributedString]) {
            if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: primary)) }
            parts.forEach(text.append)
        }
        func plain(_ string: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
            NSAttributedString(string: string, attributes: attributes)
        }

        paragraph([plain(String(localized: "Meerdere Claude Code-agents tegelijk, elk in een eigen worktree."), primary)])

        var facts: [String] = []
        if let source = model.updates.source {
            facts.append(String(localized: "Gebouwd uit \(Format.path(source.path))"))
        }
        if let version = model.claude.version { facts.append("Claude Code \(version.description)") }
        // One line each, in one paragraph (U+2028 is a line break inside a paragraph).
        if !facts.isEmpty { paragraph([plain(facts.joined(separator: "\u{2028}"), secondary)]) }

        if let repository {
            let links: [(String, String)] = [
                ("GitHub", ""),
                (String(localized: "Handleiding"), "/blob/main/docs/INSTALL.md"),
                (String(localized: "Wijzigingen"), "/blob/main/CHANGELOG.md"),
            ]
            var parts: [NSAttributedString] = []
            for (index, link) in links.enumerated() {
                guard let url = URL(string: repository.absoluteString + link.1) else { continue }
                if index > 0 { parts.append(plain(" · ", secondary)) }
                parts.append(plain(link.0, primary.merging([.link: url]) { $1 }))
            }
            paragraph(parts)
        }

        paragraph([plain(String(localized: "MIT-licentie. Gebouwd met GRDB en SwiftTerm."), secondary)])
        paragraph([plain(String(localized: "Kestrel is een onafhankelijk project, niet van Anthropic."), secondary)])
        return text
    }
}
