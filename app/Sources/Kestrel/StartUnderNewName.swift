import AppKit
import KestrelCore

/// The first start under the name Kestrel (spec, decision *Naam Kestrel*): the app bundle, the settings and the
/// data of the old name become Kestrel's.
enum StartUnderNewName {
    /// An update by the old app installed this version under the old name: rename the bundle to `Kestrel.app` and
    /// reopen it from there. True when this run should end now.
    static func renameBundleAndRelaunch() -> Bool {
        guard let target = NameMigration.renamedBundle(Bundle.main.bundleURL) else { return false }
        do {
            try FileManager.default.moveItem(at: Bundle.main.bundleURL, to: target)
            try AppRelaunch(pid: ProcessInfo.processInfo.processIdentifier, app: target,
                            supportDirectory: AppPaths.standard.supportOverride).launch()
            return true
        } catch {
            // Carry on from where it is; the next start tries again.
            return false
        }
    }

    /// Whether this run may take over the old data and settings: the real app with its own data folder.
    static var takesOver: Bool {
        Bundle.main.bundleIdentifier == NameMigration.newBundleIdentifier && AppPaths.standard.supportOverride == nil
    }

    /// The old app's settings (such as the language) where Kestrel has none; then the old ones go.
    static func copySettings() {
        guard takesOver else { return }
        let defaults = UserDefaults.standard
        guard let old = defaults.persistentDomain(forName: NameMigration.oldBundleIdentifier), !old.isEmpty else { return }
        NameMigration.copySettings(old, into: defaults, own: defaults.persistentDomain(forName: NameMigration.newBundleIdentifier) ?? [:])
        defaults.removePersistentDomain(forName: NameMigration.oldBundleIdentifier)
    }

    struct Problem: Error {
        var message: String
    }

    /// Moves the old data folder and cache before the database opens. Not while the old app still runs: it would
    /// keep writing in the folder.
    static func moveData(_ paths: AppPaths) throws {
        guard takesOver, paths.supportOverride == nil else { return }
        let (support, cache) = NameMigration.oldFolders(of: paths)
        guard FileManager.default.fileExists(atPath: support.path) else { return }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: NameMigration.oldBundleIdentifier).isEmpty {
            throw Problem(message: String(localized: "De vorige versie van deze app draait nog. Sluit die en open Kestrel opnieuw; dan neemt Kestrel je projecten en sessies over."))
        }
        do {
            _ = try NameMigration.moveData(from: support, oldCache: cache, to: paths) { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        } catch {
            throw Problem(message: String(localized: "Kestrel kon je gegevens niet overnemen: \(error.localizedDescription)"))
        }
    }
}
