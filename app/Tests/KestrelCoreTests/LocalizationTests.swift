import Foundation
import Testing
@testable import KestrelCore

/// The String Catalogs of both targets: every text has an English translation with the same arguments.
/// `scripts/sync-strings.sh` adds new texts from the code and runs these tests.
@Suite struct LocalizationTests {
    static let targets = ["KestrelCore", "Kestrel"]

    @Test(arguments: targets)
    func everyKeyHasDutchAndEnglish(target: String) throws {
        let catalog = try Self.catalog(target)
        #expect(catalog["sourceLanguage"] as? String == "nl")
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        #expect(strings.count > 100)
        var problems: [String] = []
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            if entry["shouldTranslate"] as? Bool == false { continue }
            if entry["extractionState"] as? String == "stale" {
                problems.append("\"\(key)\": no longer in the code (stale); remove it")
                continue
            }
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            let english = Self.units(localizations["en"])
            if english.isEmpty {
                problems.append("\"\(key)\": no English translation")
            }
            // The Dutch value wins from the key, so one left behind after a change in the code keeps the old text.
            if let dutch = ((localizations["nl"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String,
               dutch.replacing(/%\d+\$/, with: "%") != key.replacing(/%\d+\$/, with: "%") {
                problems.append("\"\(key)\": the Dutch text differs from the key: \"\(dutch)\"")
            }
            // Dutch is the key itself unless the catalog says otherwise (for example with numbered arguments).
            for (language, units) in [("en", english), ("nl", Self.units(localizations["nl"]))] {
                for unit in units {
                    let value = unit["value"] as? String ?? ""
                    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        problems.append("\"\(key)\": empty \(language) text")
                    } else if unit["state"] as? String != "translated" {
                        problems.append("\"\(key)\": \(language) is not marked translated")
                    } else if Self.arguments(value) != Self.arguments(key) {
                        problems.append("\"\(key)\": \(language) has other arguments: \"\(value)\"")
                    }
                }
            }
        }
        #expect(problems.isEmpty, "\(target): \(problems.count) problems\n\(problems.joined(separator: "\n"))")
    }

    @Test func argumentsAreComparedByPosition() {
        #expect(Self.arguments("%lld van %lld bezig") == ["lld", "lld"])
        #expect(Self.arguments("%2$@ in %1$lld") == ["lld", "@"])
        #expect(Self.arguments("%lld in %@") == ["lld", "@"])
        #expect(Self.arguments("100%% klaar") == [])
    }

    // MARK: - Helpers

    static func catalog(_ target: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/\(target)/Resources/Localizable.xcstrings")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try #require(object as? [String: Any])
    }

    /// The string units of one language, also those inside variations (plural, device).
    static func units(_ localization: Any?) -> [[String: Any]] {
        guard let localization = localization as? [String: Any] else { return [] }
        if let unit = localization["stringUnit"] as? [String: Any] { return [unit] }
        guard let variations = localization["variations"] as? [String: Any] else { return [] }
        return variations.values.flatMap { cases in
            (cases as? [String: Any] ?? [:]).values.flatMap { units($0) }
        }
    }

    private static var specifier: Regex<AnyRegexOutput> {
        try! Regex(#"%(?:([0-9]+)\$)?[-+ 0#']*[0-9]*(?:\.[0-9]+)?((?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcCsSaAp])"#)
    }

    /// The format arguments of a text in argument order, such as `["lld", "@"]`.
    static func arguments(_ format: String) -> [String] {
        var byPosition: [Int: String] = [:]
        var next = 1
        let specifier = specifier
        for match in format.replacing("%%", with: "").matches(of: specifier) {
            let position = match.output[1].substring.flatMap { Int($0) } ?? next
            byPosition[position] = match.output[2].substring.map(String.init) ?? ""
            next = position + 1
        }
        return byPosition.sorted { $0.key < $1.key }.map(\.value)
    }
}

/// Core's texts in both languages, independent of the language of the test runner.
@Suite struct CoreLanguageTests {
    @Test func dutchByDefault() {
        #expect(Localization.language == "nl")
        #expect(LanguageChoice.system.displayName == "Systeem")
        #expect(SessionStatus.waiting.displayName == "Wacht op jou")
        #expect(Localization.string("Wacht op jou", language: "en") != "Wacht op jou")
    }

    @Test func looksUpEitherLanguage() {
        #expect(Localization.string("Systeem", language: "en") == "System")
        #expect(Localization.string("Systeem", language: "nl") == "Systeem")
        #expect(Localization.string("Geen antwoord (exit \(Int32(3))).", language: "en") == "No answer (exit 3).")
        #expect(Localization.string("Geen antwoord (exit \(Int32(3))).", language: "nl") == "Geen antwoord (exit 3).")
        // An unknown language falls back to Dutch.
        #expect(Localization.string("Systeem", language: "de") == "Systeem")
    }

    @Test func normalizesLanguageIdentifiers() {
        #expect(Localization.normalized("en") == "en")
        #expect(Localization.normalized("en-NL") == "en")
        #expect(Localization.normalized("nl_NL") == "nl")
        #expect(Localization.normalized("de-DE") == nil)
    }

    @Test func recognizesTheContinuationMessageInBothLanguages() {
        let english = Conversation.continuationMessage(language: "en")
        #expect(english.hasPrefix("The previous turn"))
        #expect(Conversation.isContinuationMessage(english))
        #expect(Conversation.isContinuationMessage(Conversation.continuationMessage(language: "nl")))
        #expect(!Conversation.isContinuationMessage("Ga verder"))

        var conversation = Conversation()
        conversation.appendUser(english)
        #expect(conversation.items.last?.kind == .notice(.resumed))
    }

    @Test func proposalPromptAndAnswerInEnglish() throws {
        let prompt = PullRequestProposal.prompt(base: "main", branch: "fix/login", language: "en")
        #expect(prompt.contains("(branch fix/login, into main)"))
        #expect(prompt.contains("Write in English"))
        #expect(prompt.contains("\nTYPE:\n"))
        #expect(prompt.contains("\nISSUE:\n"))
        #expect(prompt.contains("otherwise leave it empty"))
        #expect(prompt.contains("\nTITLE:\n"))
        #expect(prompt.contains("\nDESCRIPTION:\n"))
        #expect(PullRequestProposal.prompt(base: "main", branch: "x", language: "nl").contains("\nTITEL:\n"))

        let parsed = try #require(PullRequestProposal.parse("TYPE:\nfix\nISSUE:\n\nTITLE:\nFix login\nCOMMIT:\nFix login\nDESCRIPTION:\n## What\nA fix"))
        #expect(parsed.kind == .fix)
        #expect(parsed.issue == nil)
        #expect(parsed.commit == "Fix login")
        #expect(parsed.title == "Fix login")
        #expect(parsed.body == "## What\nA fix")
    }
}

@Suite struct LanguageChoiceTests {
    @Test func storedInTheAppsOwnDefaults() throws {
        let suite = "kestrel-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .system)
        LanguageChoice.english.store(in: defaults)
        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .english)
        LanguageChoice.dutch.store(in: defaults)
        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .dutch)
        LanguageChoice.system.store(in: defaults)
        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .system)

        // Set by macOS (Taal en regio › Apps).
        defaults.set(["en-GB"], forKey: LanguageChoice.defaultsKey)
        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .english)
        defaults.set(["de-DE"], forKey: LanguageChoice.defaultsKey)
        #expect(LanguageChoice.stored(in: defaults, domain: suite) == .system)
    }

    @Test func languageOfEachChoice() {
        #expect(LanguageChoice.system.language(system: "en-GB") == "en")
        #expect(LanguageChoice.system.language(system: "de") == "nl")
        #expect(LanguageChoice.english.language(system: "nl") == "en")
        #expect(LanguageChoice.dutch.language(system: "en") == "nl")
        #expect(LanguageChoice.systemLanguage(preferred: ["de-DE", "en-NL", "nl-NL"]) == "en")
        #expect(LanguageChoice.systemLanguage(preferred: ["fr"]) == "nl")
        #expect(LanguageChoice.systemLanguage(preferred: []) == "nl")
    }
}

@Suite struct AppRelaunchTests {
    /// A fake `open` that writes its arguments to `opened`, one per line.
    private func fakeOpener(in dir: TempDir) throws -> (opener: String, log: URL) {
        let log = dir.url.appendingPathComponent("opened")
        try dir.file("open", """
            #!/bin/sh
            printf '%s\\n' "$@" > '\(log.path).tmp' && mv '\(log.path).tmp' '\(log.path)'
            """)
        let opener = dir.url.appendingPathComponent("open").path
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener)
        return (opener, log)
    }

    private func start(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        try process.run()
        return process
    }

    private func waitForFile(_ url: URL, timeout: Duration = TestTools.patience) async throws -> [String] {
        let deadline = ContinuousClock.now + timeout
        while !FileManager.default.fileExists(atPath: url.path) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @Test func opensTheAppWithItsDataFolder() async throws {
        let dir = try TempDir()
        let (opener, log) = try fakeOpener(in: dir)
        let gone = try start(["/usr/bin/true"])
        gone.waitUntilExit()

        try AppRelaunch(pid: gone.processIdentifier, app: URL(fileURLWithPath: "/Applications/Kestrel Proef.app"),
                        supportDirectory: "/tmp/kestrel data", opener: opener).launch()
        #expect(try await waitForFile(log) == [
            "--env", "KESTREL_SUPPORT_DIR=/tmp/kestrel data", "/Applications/Kestrel Proef.app",
        ])
    }

    @Test func waitsUntilTheAppHasQuit() async throws {
        let dir = try TempDir()
        let (opener, log) = try fakeOpener(in: dir)
        // Runs until the test quits it, so the check below does not depend on how fast the machine is.
        let running = try start(["/bin/sleep", "60"])
        defer { if running.isRunning { running.interrupt() } }

        try AppRelaunch(pid: running.processIdentifier, app: URL(fileURLWithPath: "/Applications/Kestrel.app"),
                        supportDirectory: nil, opener: opener).launch()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: log.path))
        running.interrupt()
        #expect(try await waitForFile(log) == ["/Applications/Kestrel.app"])
    }
}
