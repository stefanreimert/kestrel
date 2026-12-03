import Foundation

/// A Kestrel version like `0.3.1`, as in `VERSION`, `CHANGELOG.md` and the tags (`v0.3.1`).
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `0.3.1`, `v0.3.1` and `0.3`. Anything else (pre-release suffixes included) is nil.
    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let n = Int(part) else {
                return nil
            }
            numbers.append(n)
        }
        self.init(numbers[0], numbers[1], numbers.count == 3 ? numbers[2] : 0)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    /// The git tag for this version.
    public var tag: String { "v\(description)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Where updates come from (SPEC, "Hoe de app zichzelf bijwerkt").
public enum UpdateChannel: String, CaseIterable, Codable, Sendable {
    /// Only tagged versions (`v*`).
    case releases
    /// Every commit on `main`.
    case latest

    public var displayName: String {
        switch self {
        case .releases: localized("Releases (tags)")
        case .latest: localized("Nieuwste (main)")
        }
    }
}

extension AppSettings {
    public var channel: UpdateChannel {
        get { UpdateChannel(rawValue: updateChannel) ?? .releases }
        set { updateChannel = newValue.rawValue }
    }
}
