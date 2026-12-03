import Foundation
import os

/// The language of the texts Kestrel shows and sends to Claude: Dutch (the development language) or English.
///
/// Each target has a String Catalog (`Resources/Localizable.xcstrings`) with the Dutch text as the key. SwiftUI
/// looks up the app's texts in the main bundle, in the language macOS picked for the app (`AppleLanguages`, see
/// `LanguageChoice`). Core's texts come from Core's own catalog in `Localization.language`; the app sets that at
/// launch to the same language, and tests keep the default, Dutch.
public enum Localization {
    public static let supported = ["nl", "en"]
    public static let development = "nl"

    private struct State {
        var language = Localization.development
        var bundles: [String: Bundle] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// The language of Core's texts, `nl` or `en`.
    public static var language: String {
        get { state.withLock { $0.language } }
        set {
            let language = normalized(newValue) ?? development
            state.withLock { $0.language = language }
        }
    }

    /// For numbers and dates in Core's texts, such as "1,5 s" or "1.5 s".
    public static var locale: Locale { Locale(identifier: language) }

    /// The supported language macOS chose for `bundle` (the app), or Dutch when it chose none of them.
    public static func preferredLanguage(of bundle: Bundle = .main) -> String {
        bundle.preferredLocalizations.lazy.compactMap(normalized).first ?? development
    }

    /// `nl` or `en` for identifiers such as `en`, `en-NL` or `nl_NL`; nil for other languages.
    public static func normalized(_ identifier: String) -> String? {
        let code = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
        return supported.contains(code) ? code : nil
    }

    /// A text from Core's catalog in `language`.
    public static func string(_ value: String.LocalizationValue, language: String) -> String {
        String(localized: value, bundle: bundle(for: language))
    }

    /// The `.lproj` folder of `language` inside Core's resource bundle, as a bundle of its own, so a lookup never
    /// depends on which language macOS picks for the process (in tests that is the test runner's).
    static func bundle(for language: String) -> Bundle {
        let language = normalized(language) ?? development
        if let cached = state.withLock({ $0.bundles[language] }) { return cached }
        let bundle = Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
        state.withLock { $0.bundles[language] = bundle }
        return bundle
    }
}

/// A text from Core's String Catalog in the current language (`Localization.language`). The Dutch text is the
/// key; interpolations become format arguments (`%@`, `%lld`).
func localized(_ value: String.LocalizationValue) -> String {
    Localization.string(value, language: Localization.language)
}

/// The language the user chose for Kestrel in Instellingen: follow macOS, or always Dutch or English.
///
/// Stored as `AppleLanguages` in the app's own defaults, the same key macOS uses for a per-app language
/// (Systeeminstellingen › Algemeen › Taal en regio › Apps), so both stay in step. macOS reads it at launch, so a
/// change takes effect after a restart.
public enum LanguageChoice: String, CaseIterable, Identifiable, Sendable {
    case system, dutch = "nl", english = "en"

    public var id: String { rawValue }

    /// "Nederlands" and "English" stay in their own language, so you can always find your way back.
    public var displayName: String {
        switch self {
        case .system: localized("Systeem")
        case .dutch: "Nederlands"
        case .english: "English"
        }
    }

    public static let defaultsKey = "AppleLanguages"

    /// The choice stored in `domain` (the app's bundle identifier) of `defaults`; the global `AppleLanguages`
    /// does not count, that is the system language.
    public static func stored(in defaults: UserDefaults, domain: String) -> LanguageChoice {
        guard let languages = defaults.persistentDomain(forName: domain)?[defaultsKey] as? [String],
              let first = languages.first, let language = Localization.normalized(first) else { return .system }
        return language == "en" ? .english : .dutch
    }

    public func store(in defaults: UserDefaults) {
        switch self {
        case .system: defaults.removeObject(forKey: Self.defaultsKey)
        case .dutch, .english: defaults.set([rawValue], forKey: Self.defaultsKey)
        }
    }

    /// The language this choice gives when macOS would otherwise pick `systemLanguage`.
    public func language(system systemLanguage: String) -> String {
        self == .system ? (Localization.normalized(systemLanguage) ?? Localization.development) : rawValue
    }

    /// The supported language macOS picks from the system's preferred languages, without the app's own choice.
    public static func systemLanguage(defaults: UserDefaults = .standard) -> String {
        let preferred = defaults.persistentDomain(forName: UserDefaults.globalDomain)?[defaultsKey] as? [String]
            ?? Locale.preferredLanguages
        return systemLanguage(preferred: preferred)
    }

    static func systemLanguage(preferred: [String]) -> String {
        preferred.lazy.compactMap(Localization.normalized).first ?? Localization.development
    }
}
