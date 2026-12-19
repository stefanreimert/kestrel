import Foundation

/// The crash reports macOS keeps about Kestrel, in `~/Library/Logs/DiagnosticReports` and its folder `Retired`
/// (Besluiten, *Crashrapporten*). Kestrel only reads them; macOS cleans them up.
public struct CrashReports: Sendable {
    public var folder: URL
    /// A trial copy has an identifier of its own, so the crashes of one never show in the other.
    public var bundleIdentifier: String
    /// The reports are named after the process: `Kestrel-2026-12-19-164518.ips`.
    public var process: String

    public init(folder: URL = Self.standardFolder, bundleIdentifier: String, process: String = "Kestrel") {
        self.folder = folder
        self.bundleIdentifier = bundleIdentifier
        self.process = process
    }

    public static var standardFolder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
    }

    /// The newest reports first. A file that can't be read is skipped.
    public func newest(_ limit: Int = 5) -> [CrashReport] {
        let files = [folder, folder.appendingPathComponent("Retired", isDirectory: true)]
            .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix(process + "-") }
            // The date in the name sorts them, so older ones need not be opened.
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var reports: [CrashReport] = []
        for file in files where reports.count < limit {
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let report = CrashReport(text, file: file, bundleIdentifier: bundleIdentifier),
                  !reports.contains(where: { $0.id == report.id })
            else { continue }
            reports.append(report)
        }
        return reports
    }

    /// The crash to tell about at launch: the newest one after `seen`, the last one the user was told about. Without
    /// one (the first start with crash reports) only a crash of the past day counts, not what happened long ago.
    public static func unseen(in reports: [CrashReport], after seen: Date?, now: Date = Date()) -> CrashReport? {
        let since = seen ?? now.addingTimeInterval(-24 * 60 * 60)
        return reports.max { $0.date < $1.date }.flatMap { $0.date > since ? $0 : nil }
    }
}
