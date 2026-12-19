import Foundation

/// A crash of Kestrel as macOS wrote it down in an `.ips` file (Besluiten, *Crashrapporten*): one line of JSON with
/// what crashed, then the report itself. Only what Kestrel shows is kept; unknown and missing fields are skipped.
public struct CrashReport: Identifiable, Hashable, Sendable {
    /// One function on the stack of the crashed thread.
    public struct Frame: Hashable, Sendable {
        /// The binary it is in, e.g. `Kestrel` or `AppKit`.
        public var image: String
        public var symbol: String
        /// Only the name of the source file, never its path.
        public var file: String?
        public var line: Int?
        /// From Kestrel's own code (its packages included), not from macOS.
        public var isOwn: Bool

        /// "KestrelApp.swift:166", or only the file when macOS did not know the line.
        public var location: String? {
            guard let file else { return nil }
            return line.map { "\(file):\($0)" } ?? file
        }
    }

    public var id: String
    /// When it crashed, in whole seconds.
    public var date: Date
    public var file: URL
    public var version: String
    public var build: String?
    /// "macOS 27.2.1 (26B131)".
    public var system: String?
    /// Mach exception and signal, e.g. `EXC_BREAKPOINT` and `SIGTRAP`.
    public var type: String?
    public var signal: String?
    /// What went wrong as far as it is a fixed text of Swift or macOS: "Index out of range" or `NSRangeException`.
    public var reason: String?
    /// What the system said about it. It may hold paths or other data, so it never goes into a GitHub issue.
    public var message: String?
    public var frames: [Frame]

    /// The kind of error in one line: "Index out of range (EXC_BREAKPOINT, SIGTRAP)".
    public var kind: String {
        let codes = [type, signal].compactMap(\.self).joined(separator: ", ")
        guard let reason else { return codes }
        return codes.isEmpty ? reason : "\(reason) (\(codes))"
    }

    /// "0.26.1 (366)".
    public var versionAndBuild: String {
        build.map { "\(version) (\($0))" } ?? version
    }

    /// Where it went wrong in Kestrel's own code: its first function on the stack with a source file.
    public var origin: Frame? {
        frames.first { $0.isOwn && $0.file != nil }
    }
}

// MARK: - Reading

extension CrashReport {
    /// The `bug_type` of a crash; other `.ips` files are about memory, CPU use or faults that did not stop the app.
    private static let crashType = "309"
    private static let runtimeFailure = "Swift runtime failure: "

    /// Nil when it isn't a crash of `bundleIdentifier`, or isn't a report Kestrel can read.
    public init?(_ text: String, file: URL, bundleIdentifier: String) {
        guard let newline = text.firstIndex(where: \.isNewline),
              let header = JSONValue.parse(String(text[..<newline])),
              header["bug_type"]?.string == Self.crashType, header["bundleID"]?.string == bundleIdentifier,
              let report = JSONValue.parse(String(text[newline...])),
              let date = (report["captureTime"]?.string ?? header["timestamp"]?.string).flatMap(Self.date)
        else { return nil }
        self.file = file
        self.date = date
        id = header["incident_id"]?.string ?? file.lastPathComponent
        version = header["app_version"]?.string ?? "?"
        build = header["build_version"]?.string
        system = header["os_version"]?.string
        type = report["exception"]?["type"]?.string
        signal = report["exception"]?["signal"]?.string
        let stack = Self.frames(report)
        let failure = stack.lazy.map(\.symbol).first { $0.hasPrefix(Self.runtimeFailure) }
        reason = failure.map { String($0.dropFirst(Self.runtimeFailure.count)) }
            ?? Self.exceptionName(report["exceptionReason"]?["name"]?.string)
        message = Self.message(report)
        frames = stack
    }

    /// After an exception `lastExceptionBacktrace` is where it was thrown; the thread itself only shows the abort.
    private static func frames(_ report: JSONValue) -> [Frame] {
        let threads = report["threads"]?.array ?? []
        let crashed = report["faultingThread"]?.int.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
            ?? threads.first { $0["triggered"]?.bool == true }
        let images = report["usedImages"]?.array ?? []
        let process = report["procName"]?.string
        return (report["lastExceptionBacktrace"]?.array ?? crashed?["frames"]?.array ?? []).map { frame in
            let image = frame["imageIndex"]?.int.flatMap { images.indices.contains($0) ? images[$0]["name"]?.string : nil }
            let file = sourceFile(frame["sourceFile"]?.string)
            return Frame(
                image: image ?? "?",
                symbol: frame["symbol"]?.string ?? frame["imageOffset"]?.int.map { "+ \($0)" } ?? "?",
                file: file, line: file == nil ? nil : frame["sourceLine"]?.int,
                isOwn: image != nil && image == process)
        }
    }

    /// The name without its folder; nil for what the compiler made (`<compiler-generated>`, macros).
    private static func sourceFile(_ path: String?) -> String? {
        guard let name = path?.split(separator: "/").last, !name.hasPrefix("<"), !name.hasPrefix("@") else { return nil }
        return String(name)
    }

    /// `NSRangeException`; nil when it is anything but a plain name.
    private static func exceptionName(_ name: String?) -> String? {
        guard let name, !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            return nil
        }
        return name
    }

    private static func message(_ report: JSONValue) -> String? {
        if let composed = report["exceptionReason"]?["composed_message"]?.string, !composed.isEmpty { return composed }
        let lines = (report["asi"]?.object ?? [:]).sorted { $0.key < $1.key }
            .flatMap { $0.value.array?.compactMap(\.string) ?? [] }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "abort() called" }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// "2026-12-19 16:45:14.6840 +0100"; the number of decimals differs per field, so they are left out.
    private static func date(_ text: String) -> Date? {
        let parts = text.split(separator: " ")
        guard parts.count == 3, let time = parts[1].split(separator: ".").first else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter.date(from: "\(parts[0]) \(time) \(parts[2])")
    }
}

// MARK: - Passing it on

extension CrashReport {
    /// GitHub refuses addresses over about 8 KB.
    static let longestIssueURL = 7000

    /// The stack as text, one function per line; `limit` leaves out the last ones and says how many.
    public func stack(limit: Int = .max) -> String {
        var lines = frames.prefix(limit).enumerated().map { index, frame in
            let place = frame.location.map { "  \($0)" } ?? ""
            return "\(index)  \(frame.image)  \(frame.symbol)\(place)"
        }
        if frames.count > limit { lines.append("… \(frames.count - limit) more") }
        return lines.joined(separator: "\n")
    }

    /// In English, like everything in the repository.
    public var issueTitle: String {
        let what = reason ?? type ?? "unknown error"
        return origin.map { "Crash: \(what) in \($0.file ?? $0.image)" } ?? "Crash: \(what)"
    }

    /// Only the versions, the kind of error and the functions (Besluiten, *Crashrapporten*): the issue is public.
    public func issueBody(frameLimit: Int = .max) -> String {
        """
        Kestrel \(versionAndBuild) stopped unexpectedly on \(system ?? "macOS").

        **What were you doing?**



        **Crash**

        \(kind)

        ```
        \(stack(limit: frameLimit))
        ```
        """
    }

    /// GitHub's page for a new issue with the report filled in; the user sends it there. A long stack loses its last
    /// functions, the ones of macOS, until the address fits.
    public func issueURL(repository: URL) -> URL? {
        var limit = frames.count
        while true {
            let query = "title=\(Self.encoded(issueTitle))&body=\(Self.encoded(issueBody(frameLimit: limit)))"
            let address = "\(repository.absoluteString)/issues/new?\(query)"
            if address.utf8.count <= Self.longestIssueURL || limit == 0 { return URL(string: address) }
            limit -= 1
        }
    }

    /// Everything but letters, digits and `-._~`: `URLComponents` leaves `+` as it is, which GitHub reads as a space.
    private static func encoded(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// The first message of the agent that solves it. It stays on this Mac, so it has the message too.
    public var agentPrompt: String {
        var facts = [localized("Versie: \(versionAndBuild)"), localized("Fout: \(kind)")]
        if let system { facts.append(localized("Systeem: \(system)")) }
        if let message { facts.append(localized("Melding: \(message)")) }
        return [
            localized("Kestrel is onverwacht gestopt. Zoek de oorzaak in deze repo en los die op."),
            facts.joined(separator: "\n"),
            localized("De functies van de gecrashte thread, de laatste bovenaan:"),
            "```\n\(stack())\n```",
            localized(
                "Het rapport hoort bij versie \(version) (tag v\(version)); je branch kan nieuwer zijn, dus kijk eerst of de fout er nog in zit. Schrijf als het kan eerst een test die hierop faalt. Vind je de oorzaak niet zeker, zeg dat dan en noem wat je hebt uitgesloten."
            ),
        ].joined(separator: "\n\n")
    }

    /// The linked repo Kestrel was built from: the source folder itself, else one with the same GitHub page.
    public static func repo(in repos: [Repo], source: URL?, repository: URL?) -> Repo? {
        if let source, let match = repos.first(where: { $0.path == source.standardizedFileURL.path }) { return match }
        guard let page = repository?.absoluteString.lowercased() else { return nil }
        return repos.first { repo in
            repo.remote.flatMap(UpdateService.githubURL(remote:))?.absoluteString.lowercased() == page
        }
    }
}
