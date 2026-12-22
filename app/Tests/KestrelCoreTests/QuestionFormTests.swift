import Foundation
import Testing
@testable import KestrelCore

/// The question card's answers (Besluiten, *Vragen van Claude*).
struct QuestionFormTests {
    func option(_ label: String, _ description: String? = nil) -> Question.Option {
        Question.Option(label: label, description: description)
    }

    let keep = Question(question: "Welke wil je bewaren?", header: "Dubbele uitgave", options: [
        Question.Option(label: "De tweede", description: "Uit de import"),
        Question.Option(label: "De eerste (Recommended)", description: "Met bonnetje"),
        Question.Option(label: "Allebei", description: nil),
    ])

    let recognise = Question(question: "Waaraan herkennen?", header: "Herkennen", options: [
        Question.Option(label: "Omschrijving", description: nil),
        Question.Option(label: "Datum (Recommended)", description: nil),
        Question.Option(label: "Bedrag (aanbevolen)", description: nil),
    ], multiSelect: true)

    @Test func recommendedComesFirstWithoutItsMarker() {
        let form = QuestionForm([keep, recognise])
        #expect(form.items[0].choices.map(\.label) == ["De eerste", "De tweede", "Allebei"])
        #expect(form.items[0].choices.map(\.isRecommended) == [true, false, false])
        #expect(form.items[0].choices[0].description == "Met bonnetje")
        #expect(form.items[1].choices.map(\.label) == ["Datum", "Bedrag", "Omschrijving"])
        // A label that is only the marker stays as it is.
        #expect(QuestionForm.choice(option("(Recommended)")).label == "(Recommended)")
    }

    @Test func oneQuestionWithOneChoiceAnswersOnAClick() {
        var form = QuestionForm([keep])
        #expect(form.answersOnClick)
        form.choose("De eerste", question: 0)
        #expect(form.isComplete)
        #expect(form.answers == ["Welke wil je bewaren?": "De eerste"])
        #expect(form.summary == "De eerste")
        #expect(!QuestionForm([recognise]).answersOnClick)
        #expect(!QuestionForm([keep, keep]).answersOnClick)
    }

    @Test func moreQuestionsWaitUntilAllAreAnswered() {
        var form = QuestionForm([keep, recognise])
        form.choose("De tweede", question: 0)
        form.choose("De eerste", question: 0)
        #expect(form.items[0].chosen == ["De eerste"])
        #expect(form.answeredCount == 1)
        #expect(!form.isComplete)
        form.choose("Omschrijving", question: 1)
        form.choose("Datum", question: 1)
        form.choose("Bedrag", question: 1)
        form.choose("Omschrijving", question: 1)
        #expect(form.isComplete)
        // Several choices in the card's order, joined as the CLI expects.
        #expect(form.answers == ["Welke wil je bewaren?": "De eerste", "Waaraan herkennen?": "Datum, Bedrag"])
        #expect(form.summary == "Dubbele uitgave: De eerste · Herkennen: Datum, Bedrag")
    }

    @Test func anOwnAnswerReplacesTheChoices() {
        var form = QuestionForm([keep, recognise])
        form.choose("Datum", question: 1)
        form.setOwn("  Datum en rekening  ", question: 1)
        #expect(form.items[1].chosen.isEmpty)
        #expect(form.items[1].answer == "Datum en rekening")
        // Spaces alone are no answer and keep what was chosen.
        form.choose("Allebei", question: 0)
        form.setOwn("   ", question: 0)
        #expect(form.items[0].chosen == ["Allebei"])
        // Choosing again clears the own answer.
        form.choose("Bedrag", question: 1)
        #expect(form.items[1].own.isEmpty)
        #expect(form.answers["Waaraan herkennen?"] == "Bedrag")
    }

    /// One place to type an answer: the message field for a question that a click answers, otherwise the card.
    @Test func onlyOneSimpleQuestionIsAnsweredInTheMessageField() {
        func asks(_ multiSelect: [Bool], tool: String = "AskUserQuestion", agentId: String? = nil) -> Bool {
            let questions = multiSelect.enumerated().map { index, multi in
                JSONValue.object(["question": .string("Vraag \(index)?"), "multiSelect": .bool(multi),
                                  "options": .array([.object(["label": .string("Ja")]), .object(["label": .string("Nee")])])])
            }
            var request = PermissionRequest(requestId: "r", toolName: tool, input: .object(["questions": .array(questions)]))
            request.agentId = agentId
            return PendingRequest(sessionId: 1, request: request).isAnsweredInMessageField
        }
        #expect(asks([false]))
        #expect(!asks([true]))
        #expect(!asks([false, false]))
        #expect(!asks([]))
        // The message field talks to the agent itself, not to its helpers.
        #expect(!asks([false], agentId: "a1"))
        #expect(!asks([false], tool: "Bash"))
    }

    @Test func outOfRangeChangesNothing() {
        var form = QuestionForm([keep])
        form.choose("De eerste", question: 3)
        form.setOwn("x", question: -1)
        #expect(form.answeredCount == 0)
        #expect(!QuestionForm([]).isComplete)
    }
}
