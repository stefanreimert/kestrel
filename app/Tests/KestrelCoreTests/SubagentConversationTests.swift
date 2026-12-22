import Foundation
import Testing
@testable import KestrelCore

/// The focus pane of a subagent shows what it did as a conversation like its main agent's (Besluiten, *Hulpagent van
/// dichtbij*): each step with its own result, and the report once.
@Suite struct SubagentConversationTests {
    func node(_ status: SubagentNode.Status, subject: String = "Tel regels", report: String? = nil) -> SubagentNode {
        SubagentNode(id: "a1", kind: .agent, depth: 1, name: "Explore", subject: subject, report: report, status: status,
                     startedAt: Date(timeIntervalSince1970: 0))
    }

    func conversation(_ lines: [String], _ node: SubagentNode) -> SubagentConversation {
        SubagentConversation(TranscriptReader.parse(lines, sidechain: true), of: node)
    }

    func assistant(_ blocks: String) -> String {
        #"{"type":"assistant","isSidechain":true,"message":{"role":"assistant","content":["# + blocks + "]}}"
    }

    func user(_ blocks: String) -> String {
        #"{"type":"user","isSidechain":true,"message":{"role":"user","content":["# + blocks + "]}}"
    }

    func text(_ text: String) -> String { #"{"type":"text","text":"\#(text)"}"# }
    func read(_ id: String, _ path: String) -> String {
        #"{"type":"tool_use","id":"\#(id)","name":"Read","input":{"file_path":"\#(path)"}}"#
    }
    func bash(_ id: String, _ command: String) -> String {
        #"{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}"#
    }
    func handback(_ id: String, _ message: String) -> String {
        #"{"type":"tool_use","id":"\#(id)","name":"SubagentHandback","input":{"message":"\#(message)"}}"#
    }
    func result(_ id: String, _ content: String, isError: Bool = false) -> String {
        #"{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(content)","is_error":\#(isError)}"#
    }
    func texts(_ conversation: Conversation) -> [String] {
        conversation.items.compactMap { if case .assistant(let text) = $0.kind { text } else { nil } }
    }

    // MARK: Steps

    @Test func stepsThatRanAtOnceKeepTheirOwnResult() {
        let shown = conversation([
            user(text("Zoek het uit")),
            assistant(text("Ik kijk.")),
            assistant(bash("t1", "npm test")),
            assistant(bash("t2", "git status")),
            user(result("t2", "schoon")),
            user(result("t1", "3 geslaagd")),
        ], node(.running)).conversation
        // Its instructions are not in it: the pane shows them above it.
        #expect(texts(shown) == ["Ik kijk."])
        #expect(shown.firstUserItemId == nil)
        let calls = shown.items.compactMap(\.toolCall)
        #expect(calls.map(\.summary) == ["npm test", "git status"])
        #expect(calls.map(\.result) == ["3 geslaagd", "schoon"])
    }

    /// It answered at once, without a step: then there is a report and nothing above it, which is not "no transcript".
    @Test func onlyAReportIsNoMissingTranscript() {
        let shown = conversation([user(text("Hoeveel?")), assistant(text("Drie."))], node(.done, report: "Drie."))
        #expect(shown.report == "Drie." && shown.conversation.isEmpty)
        #expect(shown.hasTranscript)
        #expect(!conversation([], node(.done, report: "Drie.")).hasTranscript)
    }

    @Test func readingFoldsAsInTheMainConversation() {
        let shown = conversation([
            user(text("Zoek het uit")),
            assistant(read("t1", "/tmp/a.txt")), assistant(read("t2", "/tmp/b.txt")),
            user(result("t1", "a")), user(result("t2", "b")),
        ], node(.done)).conversation
        guard case .folded(let calls, _)? = ConversationLayout.blocks(shown.items).first else {
            Issue.record("the two reads did not fold")
            return
        }
        #expect(ConversationLayout.summary(calls) == "2 bestanden gelezen")
    }

    @Test func aStepWithoutAnAnswerEndsWithAStoppedSubagent() {
        let lines = [user(text("Wacht")), assistant(bash("t1", "sleep 20"))]
        #expect(conversation(lines, node(.running)).conversation.items.first?.toolCall?.isFinished == false)
        for status in [SubagentNode.Status.stopped, .failed] {
            let call = conversation(lines, node(status)).conversation.items.first?.toolCall
            #expect(call?.isError == true)
            #expect(call?.output?.lines == ["gestopt"])
        }
    }

    @Test func theStoppedSubagentOfAProbe() throws {
        let url = Fixtures.cli("agent-tree-stop.subagents/agent-a8342cb56da25d891.jsonl")
        // In the main transcript sidechain lines are skipped; a subagent's own transcript has only those.
        #expect(TranscriptReader.read(url).isEmpty)
        // The CLI gives the description of a stopped subagent as its summary: that is no report.
        let shown = SubagentConversation.read(url, of: node(.stopped, subject: "Run delayed echo command",
                                                            report: "Run delayed echo command"))
        #expect(shown.report == nil)
        #expect(shown.conversation.items.count == 2)
        let call = try #require(shown.conversation.items.first?.toolCall)
        #expect(call.name == "Bash" && call.isError)
        #expect(shown.conversation.items.last?.kind == .notice(.interrupted))
    }

    @Test func whatTheUserToldTheMainAgentIsNotAMessageToTheSubagent() {
        func queued(_ extra: String) -> String {
            #"{"type":"attachment","isSidechain":true,"attachment":{"type":"queued_command","prompt":"Ga verder""# + extra + "}}"
        }
        #expect(TranscriptReader.parse([queued("")], sidechain: true).count == 1)
        #expect(TranscriptReader.parse([queued(#","isMeta":true,"forwardedIntent":{"lineage":"x"}"#)], sidechain: true).isEmpty)
    }

    // MARK: The report

    @Test func theReportOfAProbeShowsOnce() throws {
        let url = Fixtures.cli("agent-handback.subagents/agent-ae30898da5acf1b69.jsonl")
        let report = SubagentHandbackTests().report
        let done = SubagentConversation.read(url, of: node(.done, report: report))
        #expect(done.report == report)
        // Two commands; not the report, the handback's receipt or the reminder about it.
        #expect(done.conversation.items.map { $0.toolCall?.name } == ["Bash", "Bash"])
        #expect(done.conversation.items.allSatisfy { $0.toolCall?.isFinished == true })
        // A run from before v0.23.1 kept the CLI's pointer: the transcript has the report.
        #expect(SubagentConversation.read(url, of: node(.done, report: "This agent's report was delivered to you")).report == report)
        // Until the tree knows it ended, the report is text of the conversation.
        let running = SubagentConversation.read(url, of: node(.running))
        #expect(running.report == nil)
        #expect(texts(running.conversation) == [report])
    }

    @Test func aReportWithoutAHandbackShowsOnce() {
        let lines = [user(text("Tel")), assistant(text("Ik tel.")), assistant(text("Vier regels.\\n"))]
        let shown = conversation(lines, node(.done, report: "Vier regels."))
        #expect(shown.report == "Vier regels.")
        #expect(texts(shown.conversation) == ["Ik tel."])
        // A summary that says something else leaves the text alone.
        let other = conversation(lines, node(.done, report: "Klaar"))
        #expect(other.report == "Klaar")
        #expect(texts(other.conversation).count == 2)
    }

    @Test func aHandbackThatFailedShowsItsTextAndError() {
        let shown = conversation([
            user(text("Tel")), assistant(handback("h1", "Klaar")), user(result("h1", "Error: no caller", isError: true)),
        ], node(.failed))
        #expect(shown.report == nil)
        #expect(texts(shown.conversation) == ["Klaar"])
        #expect(shown.conversation.items.last?.toolCall?.output?.lines == ["Error: no caller"])
    }

    @Test func workAfterAHandbackKeepsTheEarlierReportInItsPlace() {
        let shown = conversation([
            user(text("Tel")), assistant(handback("h1", "Eerste")), user(result("h1", "ok")),
            assistant(bash("t1", "wc -l a.txt")), user(result("t1", "4")),
            assistant(handback("h2", "Tweede")), user(result("h2", "ok")),
        ], node(.done, report: "Tweede"))
        #expect(shown.report == "Tweede")
        #expect(texts(shown.conversation) == ["Eerste"])
        #expect(shown.conversation.items.count == 2)
    }

    @Test func anEmptyTranscriptStillGivesTheReport() {
        let shown = SubagentConversation([], of: node(.done, report: "Vier regels."))
        #expect(shown.conversation.isEmpty && shown.report == "Vier regels.")
        #expect(SubagentConversation.read(URL(fileURLWithPath: "/tmp/kestrel-weg.jsonl"), of: node(.running)) == SubagentConversation())
        #expect(TranscriptReader.size(of: URL(fileURLWithPath: "/tmp/kestrel-weg.jsonl")) == nil)
    }
}
