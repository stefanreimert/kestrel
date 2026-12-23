import Foundation
import GRDB

/// A permission request, question or plan from Claude that waits for the user (table `pendingRequest`).
///
/// Open requests belong to a running `claude` process. When that process stops, or the CLI withdraws the request
/// (`control_cancel_request`), it is *vervallen*; after `--resume` Claude asks again when it still needs to.
public struct PendingRequest: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum State: String, Codable, Sendable {
        case open
        case allowed
        case denied
        /// A question or plan that got an answer.
        case answered
        /// Withdrawn by the CLI or left open when the process stopped.
        case expired
    }

    public var id: Int64?
    public var sessionId: Int64
    /// The CLI's `request_id`; only valid for the process that sent it.
    public var requestId: String
    public var toolUseId: String?
    /// The subagent that asks (`agent_id`); nil = the main agent.
    public var agentId: String?
    public var kind: PermissionRequest.Kind
    public var tool: String
    /// `input` of the request, as JSON.
    public var input: String
    public var details: String?
    /// Why auto mode asks after blocking the call 3 times in a row (`decision_reason`); nil for other requests.
    public var reason: String?
    /// `permission_suggestions`, as JSON.
    public var suggestions: String
    public var createdAt: Date
    public var answeredAt: Date?
    public var state: State
    /// What the user answered, in words (for the conversation and the logs).
    public var answer: String?
    /// The connection that the project chat asks to read from, by its name in the CLI (Besluiten, *Projectchat leest
    /// GitHub en koppelingen*); nil for any other request.
    public var connection: String?
    /// The connection a tool belongs to, by its name in the CLI; nil for a built-in tool.
    public var server: String?

    public static let databaseTableName = "pendingRequest"

    /// Leaves out what comes after the `?` or `#` in the page a server wanted the user to visit: it can hold a one-time
    /// code, and once the request is closed nobody needs it.
    mutating func forgetAddress() {
        guard let address = request.serverQuestion?.address, let end = address.firstIndex(where: { "?#".contains($0) }),
              var object = JSONValue.parse(input)?.object else { return }
        object["url"] = .string(String(address[..<end]))
        input = JSONValue.object(object).compactText
    }

    /// The message field is where you type your own answer: a question of the agent itself that one click answers.
    /// With more questions, or more choices per question, the card has a field per question and the message field
    /// stays an ordinary one (Besluiten, *Vragen van Claude*).
    public var isAnsweredInMessageField: Bool {
        kind == .question && agentId == nil && QuestionForm(request.questions).answersOnClick
    }

    public init(sessionId: Int64, request: PermissionRequest, connection: String? = nil, createdAt: Date = Date()) {
        self.sessionId = sessionId
        requestId = request.requestId
        toolUseId = request.toolUseId
        agentId = request.agentId
        kind = request.kind
        tool = request.toolName
        input = request.input.compactText
        details = request.description
        reason = request.isClassifierBlock ? request.decisionReason ?? "" : nil
        suggestions = JSONValue.array(request.suggestions).compactText
        self.connection = connection
        server = request.server
        self.createdAt = createdAt
        state = .open
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isOpen: Bool { state == .open }

    /// The request as the CLI sent it.
    public var request: PermissionRequest {
        PermissionRequest(requestId: requestId, toolName: tool, input: JSONValue.parse(input) ?? .object([:]),
                          description: details, toolUseId: toolUseId,
                          suggestions: JSONValue.parse(suggestions)?.array ?? [], agentId: agentId,
                          decisionReasonType: reason == nil ? nil : "classifier", decisionReason: reason, server: server)
    }
}
