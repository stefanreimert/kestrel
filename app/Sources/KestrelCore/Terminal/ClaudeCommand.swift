import Foundation

/// A shell command Claude ran with its Bash tool, for *Commando's van Claude* (Terminal.html) and *Controles*
/// (Diff.html).
public struct ClaudeCommand: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case running, succeeded, failed
    }

    /// The tool call id.
    public var id: String
    public var command: String
    /// Claude's own description of the command, when it gave one.
    public var description: String?
    public var state: State
    public var output: String
    public var duration: TimeInterval?

    /// The first line of the command.
    public var title: String {
        command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
    }

    /// All Bash calls of a conversation, newest first.
    public static func list(from conversation: Conversation) -> [ClaudeCommand] {
        conversation.items.reversed().compactMap { item in
            guard case .tool(let call) = item.kind, call.name == "Bash",
                  let command = call.input["command"]?.string, !command.isEmpty else { return nil }
            let state: State = call.result == nil ? .running : (call.isError ? .failed : .succeeded)
            let description = call.input["description"]?.string
            return ClaudeCommand(
                id: call.id, command: command, description: description?.isEmpty == false ? description : nil,
                state: state, output: call.result ?? "", duration: call.duration)
        }
    }

    /// Commands that check the work (tests, builds, linters, type checks), for *Controles* in the diff:
    /// the newest run of each.
    public static func checks(from conversation: Conversation) -> [ClaudeCommand] {
        var seen = Set<String>()
        return list(from: conversation).filter { command in
            guard isCheck(command.command) else { return false }
            return seen.insert(command.command).inserted
        }
    }

    static let checkWords = [
        "test", "tests", "pytest", "jest", "vitest", "mocha", "rspec", "phpunit", "check", "lint", "eslint", "ruff", "flake8",
        "mypy", "tsc", "clippy", "build", "typecheck", "type-check", "swiftlint", "golangci-lint", "rubocop", "prettier",
    ]

    static func isCheck(_ command: String) -> Bool {
        let words = command.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-") })
        return words.contains { checkWords.contains(String($0.drop { $0 == "-" })) }
    }
}
