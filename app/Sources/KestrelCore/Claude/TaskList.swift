import Foundation

/// How far an agent is in its task list: "3/7".
public struct TaskProgress: Sendable, Hashable {
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }

    public var label: String { "\(done)/\(total)" }
}

/// Claude's own task list in a session (NOTES, "Takenlijst"): what `TaskCreate` and `TaskUpdate` built up, or the
/// older `TodoWrite`. Kestrel only reads along, for the progress in the tree and beside the conversation.
public struct TaskList: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Identifiable {
        public enum Status: String, Sendable {
            case pending, inProgress = "in_progress", completed
        }

        public var id: String
        public var subject: String
        public var status: Status
    }

    public private(set) var items: [Item] = []

    public init() {}

    public var isEmpty: Bool { items.isEmpty }
    public var done: Int { items.filter { $0.status == .completed }.count }
    /// Nil without a task list.
    public var progress: TaskProgress? { isEmpty ? nil : TaskProgress(done: done, total: items.count) }
    /// What it works on now.
    public var current: Item? { items.first { $0.status == .inProgress } }

    /// Applies a tool call that has its result. Other tools, failed calls and shapes it does not know change nothing.
    public mutating func apply(_ call: ToolCall) {
        guard call.isFinished, !call.isError else { return }
        switch call.name {
        case "TaskCreate":
            guard let subject = call.input["subject"]?.string, !subject.isEmpty else { return }
            // A new round: what was all done makes room.
            if !items.isEmpty, items.allSatisfy({ $0.status == .completed }) { items = [] }
            let id = Self.createdId(call.result) ?? "call-\(call.id)"
            guard !items.contains(where: { $0.id == id }) else { return }
            items.append(Item(id: id, subject: subject, status: .pending))
        case "TaskUpdate":
            guard let id = call.input["taskId"]?.string ?? call.input["taskId"]?.int.map(String.init),
                  let index = items.firstIndex(where: { $0.id == id }) else { return }
            if let subject = call.input["subject"]?.string, !subject.isEmpty { items[index].subject = subject }
            guard let status = call.input["status"]?.string else { return }
            if status == "deleted" {
                items.remove(at: index)
            } else if let status = Item.Status(rawValue: status) {
                items[index].status = status
            }
        case "TodoWrite":
            guard let todos = call.input["todos"]?.array else { return }
            items = todos.enumerated().compactMap { index, todo in
                guard let subject = todo["content"]?.string, !subject.isEmpty else { return nil }
                let status = todo["status"]?.string.flatMap(Item.Status.init(rawValue:)) ?? .pending
                return Item(id: todo["id"]?.string ?? String(index + 1), subject: subject, status: status)
            }
        default:
            break
        }
    }

    /// The id from `Task #3 created successfully: …`.
    static func createdId(_ result: String?) -> String? {
        guard let result, let hash = result.firstIndex(of: "#") else { return nil }
        let digits = result[result.index(after: hash)...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
}
