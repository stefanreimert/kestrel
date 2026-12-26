import SwiftUI
import KestrelCore

/// What a `/` in the message field of an agent offers now (Besluiten, *Skills in het berichtveld*).
struct SlashSuggestion {
    /// Everything the list can offer in this repo; empty while the CLI has not named its commands there.
    var commands: [SlashCommand] = []
    /// What is typed after the `/`; nil when the field holds no command that is still being typed.
    var query: String?
    /// What is typed is a whole command already, also one the list leaves out (`/model`): ↩ sends it.
    var isTypedInFull = false

    var matches: [SlashCommand] {
        query.map { SlashCommands.matches($0, in: commands) } ?? []
    }

    /// Nothing is known yet and only the `/` stands there: the list says when it will know.
    var isUnknown: Bool { commands.isEmpty && query == "" }

    /// Text that can be no command (`/Users/…`, `/tmp`) opens nothing.
    var isOpen: Bool { !matches.isEmpty || isUnknown }
}

/// The list above the message field: a row per command, the chosen one marked as in the search panel.
struct SlashCommandList: View {
    var suggestion: SlashSuggestion
    var selection: Int
    var onChoose: (SlashCommand) -> Void

    private static let rowHeight: CGFloat = 24
    private static let visibleRows = 8

    /// How high the list is: the field puts it that far above itself.
    static func height(of suggestion: SlashSuggestion) -> CGFloat {
        CGFloat(min(max(suggestion.matches.count, 1), visibleRows)) * rowHeight + 8
    }

    var body: some View {
        let commands = suggestion.matches
        Group {
            if commands.isEmpty {
                Text("Claude noemt zijn skills zodra de sessie draait")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            } else {
                rows(commands)
            }
        }
        .frame(height: Self.height(of: suggestion))
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skills en commando's")
    }

    private func rows(_ commands: [SlashCommand]) -> some View {
        let nameWidth = Self.nameWidth(commands)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(commands.enumerated()), id: \.element.name) { index, command in
                        SlashCommandRow(command: command, nameWidth: nameWidth, isSelected: index == selection) {
                            onChoose(command)
                        }
                        .frame(height: Self.rowHeight)
                        .id(command.name)
                    }
                }
                .padding(4)
            }
            .onChange(of: selection) {
                guard commands.indices.contains(selection) else { return }
                proxy.scrollTo(commands[selection].name)
            }
        }
    }

    /// The names in one column, so the descriptions start under each other. A very long name is cut in the middle.
    private static func nameWidth(_ commands: [SlashCommand]) -> CGFloat {
        let longest = commands.map(\.name.count).max() ?? 0
        return CGFloat(min(longest, 22) + 1) * 7.3 + 4
    }
}

private struct SlashCommandRow: View {
    var command: SlashCommand
    var nameWidth: CGFloat
    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(verbatim: "/" + command.name)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: nameWidth, alignment: .leading)
                Text(verbatim: command.description)
                    .font(.callout)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let origin {
                    Text(verbatim: origin)
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color(nsColor: .tertiaryLabelColor))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(command.description)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Whose it is, for what does not come with Claude Code itself.
    private var origin: String? {
        switch command.origin {
        case .repo: "repo"
        case .synced: "claude.ai"
        case .user, .builtin: nil
        }
    }
}
