import Foundation

/// The answers to an `AskUserQuestion` as the user fills them in (spec, Besluiten *Vragen van Claude*): per question
/// the options with the recommended ones on top, one or more chosen, or an answer of their own.
public struct QuestionForm: Sendable, Equatable {
    /// An option as the card shows it.
    public struct Choice: Sendable, Equatable, Identifiable {
        /// The label without "(Recommended)".
        public var label: String
        public var description: String?
        /// Claude marked it "(Recommended)": what it would choose itself.
        public var isRecommended: Bool
        public var id: String { label }
    }

    public struct Item: Sendable, Equatable, Identifiable {
        public var question: Question
        /// Recommended first, otherwise in Claude's order.
        public var choices: [Choice]
        /// Labels of the chosen options.
        public var chosen: Set<String> = []
        /// An answer of the user's own; typing one replaces the chosen options.
        public var own: String = ""

        public var id: String { question.question }

        /// What goes back to Claude for this question: the own answer, or the chosen labels in the card's order.
        public var answer: String {
            let typed = own.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty { return typed }
            return Question.join(choices.map(\.label).filter(chosen.contains))
        }

        public var isAnswered: Bool { !answer.isEmpty }
    }

    public private(set) var items: [Item]

    public init(_ questions: [Question]) {
        items = questions.map { question in
            let choices = question.options.map(Self.choice)
            return Item(question: question, choices: choices.filter(\.isRecommended) + choices.filter { !$0.isRecommended })
        }
    }

    /// One question with one choice: a click on an option is the answer, without *Antwoord sturen*.
    public var answersOnClick: Bool {
        items.count == 1 && !items[0].question.multiSelect
    }

    /// Chooses an option: the only one for a single choice, on or off for a multiple choice. It clears an own answer.
    public mutating func choose(_ label: String, question index: Int) {
        guard items.indices.contains(index) else { return }
        var item = items[index]
        if item.question.multiSelect {
            if item.chosen.contains(label) { item.chosen.remove(label) } else { item.chosen.insert(label) }
        } else {
            item.chosen = [label]
        }
        item.own = ""
        items[index] = item
    }

    /// An own answer; when it has text, the chosen options go.
    public mutating func setOwn(_ text: String, question index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].own = text
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items[index].chosen = [] }
    }

    public var answeredCount: Int { items.filter(\.isAnswered).count }

    /// Every question has an answer: *Antwoord sturen* works.
    public var isComplete: Bool { !items.isEmpty && answeredCount == items.count }

    /// Per question text its answer, for `PermissionRequest.answering`.
    public var answers: [String: String] {
        Dictionary(items.map { ($0.question.question, $0.answer) }, uniquingKeysWith: { a, _ in a })
    }

    /// The line in the conversation: the answer, or with more questions "Kopje: antwoord · Kopje: antwoord".
    public var summary: String {
        guard items.count > 1 else { return items.first?.answer ?? "" }
        return items.map { item in
            let header = item.question.header?.trimmingCharacters(in: .whitespaces) ?? ""
            return header.isEmpty ? item.answer : "\(header): \(item.answer)"
        }.joined(separator: " · ")
    }

    // MARK: Recommended

    /// "(Recommended)" at the end of a label, as Claude writes it; in Dutch "(Aanbevolen)".
    static let markers = ["(recommended)", "(aanbevolen)"]

    static func choice(_ option: Question.Option) -> Choice {
        let trimmed = option.label.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        for marker in markers where lower.hasSuffix(marker) {
            let label = String(trimmed.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
            if !label.isEmpty { return Choice(label: label, description: option.description, isRecommended: true) }
        }
        return Choice(label: trimmed, description: option.description, isRecommended: false)
    }
}
