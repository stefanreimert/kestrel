import Foundation

/// A question of an MCP server to the user, in the middle of one of its actions (`elicitation`; NOTES, *MCP-servers zoals
/// in de terminal*): a form with the fields it asks for, or a web page to visit.
public struct ServerQuestion: Sendable, Equatable {
    /// The `subtype` of the request, and the `tool` Kestrel keeps it under; no tool of Claude Code has this name.
    public static let tool = "elicitation"

    public var message: String
    /// The web page to visit, as the server gave it; nil for a form.
    public var address: String?
    /// What the form asks. Without fields the server only wants a yes.
    public var fields: [Field]

    /// Reads the request; nil when it is not one Kestrel knows how to show.
    public init?(_ request: JSONValue) {
        guard request["subtype"]?.string == Self.tool, let message = request["message"]?.string else { return nil }
        self.message = message
        fields = []
        switch request["mode"]?.string ?? "form" {
        case "url":
            guard let address = request["url"]?.string else { return nil }
            self.address = address
        case "form":
            let schema = request["requested_schema"]
            let properties = schema?["properties"]?.object ?? [:]
            let required = Set((schema?["required"]?.array ?? []).compactMap(\.string))
            let order = (request["property_order"]?.array ?? []).compactMap(\.string).filter { properties[$0] != nil }
            // JSON has no order of its own: what the CLI does not put in order comes last.
            let names = order + properties.keys.filter { !order.contains($0) }.sorted()
            fields = names.map { Field(name: $0, schema: properties[$0] ?? .null, isRequired: required.contains($0)) }
        default:
            return nil
        }
    }

    /// The page, when it is one to open: `https`, or `http` on this Mac, as for a login.
    public var page: URL? { address.flatMap(Connections.loginPage) }

    /// One field of the form: a flat JSON schema, as MCP allows.
    public struct Field: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case text
            case email
            case link
            case day
            case moment
            case number(whole: Bool)
            case yesNo
            /// One of `options`.
            case choice
            /// Any of `options`.
            case choices
        }

        public struct Option: Sendable, Equatable, Identifiable {
            /// What goes to the server.
            public var value: String
            public var label: String
            public var id: String { value }
        }

        /// The key in the answer.
        public var name: String
        public var title: String
        public var details: String?
        public var isRequired: Bool
        public var kind: Kind
        public var options: [Option] = []
        /// The limits the server gives: of a number its value, of a text its length, of several choices how many.
        public var minimum: Double?
        public var maximum: Double?
        /// What the server fills in beforehand.
        var preset: JSONValue?

        public var id: String { name }

        init(name: String, schema: JSONValue, isRequired: Bool) {
            self.name = name
            self.isRequired = isRequired
            title = schema["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? name
            details = schema["description"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            preset = schema["default"]
            switch schema["type"]?.string {
            case "boolean":
                kind = .yesNo
            case "integer", "number":
                kind = .number(whole: schema["type"]?.string == "integer")
                minimum = schema["minimum"]?.double
                maximum = schema["maximum"]?.double
            case "array":
                kind = .choices
                options = Self.options(schema["items"])
                minimum = schema["minItems"]?.double
                maximum = schema["maxItems"]?.double
            default:
                // What Kestrel does not know becomes a field to type in; the server says when it cannot use it.
                options = Self.options(schema)
                kind = switch schema["format"]?.string {
                case _ where !options.isEmpty: .choice
                case "email": .email
                case "uri": .link
                case "date": .day
                case "date-time": .moment
                default: .text
                }
                minimum = schema["minLength"]?.double
                maximum = schema["maxLength"]?.double
            }
        }

        /// `enum` with or without `enumNames`, or a list of `const` with a `title`.
        private static func options(_ schema: JSONValue?) -> [Option] {
            if let titled = (schema?["oneOf"] ?? schema?["anyOf"])?.array {
                return titled.compactMap { item in
                    item["const"]?.string.map { Option(value: $0, label: item["title"]?.string ?? $0) }
                }
            }
            let labels = (schema?["enumNames"]?.array ?? []).map(\.string)
            return (schema?["enum"]?.array ?? []).enumerated().compactMap { index, value in
                value.string.map { Option(value: $0, label: (labels.indices.contains(index) ? labels[index] : nil) ?? $0) }
            }
        }
    }

    /// What the user does with it.
    public enum Reply: Sendable, Equatable {
        /// The filled-in form, or nil for a page that was visited.
        case accept(JSONValue?)
        case decline

        /// The `response` object of the `control_response`.
        public var json: JSONValue {
            switch self {
            case .accept(let content?): ["action": "accept", "content": content]
            case .accept(nil): ["action": "accept"]
            case .decline: ["action": "decline"]
            }
        }
    }
}

/// The form of a `ServerQuestion` as the user fills it in.
public struct ServerForm: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Identifiable {
        public var field: ServerQuestion.Field
        /// What is typed; not for a choice or a yes/no.
        public var text = ""
        public var isOn = false
        /// Values of the chosen options.
        public var chosen: Set<String> = []

        public var id: String { field.name }
    }

    public var items: [Item]

    public init(_ question: ServerQuestion) {
        items = question.fields.map { field in
            var item = Item(field: field)
            switch field.kind {
            case .yesNo: item.isOn = field.preset?.bool ?? false
            case .choice, .choices:
                let preset = field.preset?.array?.compactMap(\.string) ?? [field.preset?.string].compactMap { $0 }
                item.chosen = Set(preset).intersection(field.options.map(\.value))
            case .number: item.text = field.preset?.double.map { JSONValue.number($0).compactText } ?? ""
            default: item.text = field.preset?.string ?? ""
            }
            return item
        }
    }

    /// Nothing is missing or wrong: *Versturen* works.
    public var isComplete: Bool { items.allSatisfy { $0.isFilled ? $0.problem == nil : !$0.field.isRequired } }

    /// What goes to the server: only what is filled in, and every yes/no as it stands.
    public var content: JSONValue {
        .object(Dictionary(items.compactMap { item in item.value.map { (item.field.name, $0) } }, uniquingKeysWith: { a, _ in a }))
    }
}

extension ServerForm.Item {
    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var isFilled: Bool {
        switch field.kind {
        case .yesNo: true
        case .choice, .choices: !chosen.isEmpty
        default: !typed.isEmpty
        }
    }

    /// Why the server would not take what is filled in; nil when it is fine or still empty.
    public var problem: String? {
        guard isFilled else { return nil }
        switch field.kind {
        case .yesNo, .choice: return nil
        case .choices:
            if let least = field.minimum, Double(chosen.count) < least { return localized("Kies er minstens \(Self.text(least)).") }
            if let most = field.maximum, Double(chosen.count) > most { return localized("Kies er hooguit \(Self.text(most)).") }
            return nil
        case .number(let whole):
            guard let number else { return whole ? localized("Vul een heel getal in.") : localized("Vul een getal in.") }
            if let least = field.minimum, number < least { return localized("Minstens \(Self.text(least)).") }
            if let most = field.maximum, number > most { return localized("Hooguit \(Self.text(most)).") }
            return nil
        case .email:
            let parts = typed.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), !typed.contains(" ") else {
                return localized("Vul een e-mailadres in.")
            }
        case .link:
            guard URL(string: typed)?.scheme != nil else { return localized("Vul een volledig webadres in, met https:// ervoor.") }
        case .day:
            guard Self.day(typed) else { return localized("Vul een datum in als 2026-12-24.") }
        case .moment:
            guard Self.moment(typed) != nil else { return localized("Vul een datum en tijd in als 2026-12-24 09:30.") }
        case .text: break
        }
        if let least = field.minimum, Double(typed.count) < least { return localized("Minstens \(Self.text(least)) tekens.") }
        if let most = field.maximum, Double(typed.count) > most { return localized("Hooguit \(Self.text(most)) tekens.") }
        return nil
    }

    var value: JSONValue? {
        guard isFilled else { return nil }
        switch field.kind {
        case .yesNo: return .bool(isOn)
        case .choice: return field.options.first { chosen.contains($0.value) }.map { .string($0.value) }
        case .choices: return .array(field.options.filter { chosen.contains($0.value) }.map { .string($0.value) })
        case .number: return number.map(JSONValue.number)
        case .moment: return Self.moment(typed).map(JSONValue.string)
        default: return .string(typed)
        }
    }

    /// The typed number, also with a comma as the Dutch write it.
    private var number: Double? {
        guard let number = Double(typed.replacingOccurrences(of: ",", with: ".")), number.isFinite else { return nil }
        if case .number(whole: true) = field.kind, number.rounded() != number { return nil }
        return number
    }

    private static func text(_ limit: Double) -> String { JSONValue.number(limit).compactText }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }

    private static func day(_ text: String) -> Bool {
        text.count == 10 && formatter("yyyy-MM-dd").date(from: text) != nil
    }

    /// A moment as the server wants it (RFC 3339): as typed when it is one, else "2026-12-24 09:30" on this Mac's clock.
    private static func moment(_ text: String) -> String? {
        let full = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [.withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds]] {
            full.formatOptions = options
            if full.date(from: text) != nil { return text }
        }
        guard let date = formatter("yyyy-MM-dd HH:mm").date(from: text) else { return nil }
        full.formatOptions = .withInternetDateTime
        full.timeZone = .current
        return full.string(from: date)
    }
}

extension StdinMessage {
    /// Answers the question of an MCP server.
    public static func serverReply(_ requestId: String, _ reply: ServerQuestion.Reply) -> String {
        line(["type": "control_response",
              "response": ["subtype": "success", "request_id": .string(requestId), "response": reply.json]])
    }
}
