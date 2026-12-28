import Foundation
import Observation
import KestrelCore

/// Claude Code bijwerken with Homebrew (Instellingen › Updates; Besluiten, *Claude Code bijwerken*). Kestrel runs
/// `brew upgrade --cask` only when you click; running sessions keep the version they started with.
@MainActor @Observable
final class ClaudeCodeUpdates {
    enum Phase: Equatable {
        case idle
        case checking
        case upgrading
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var cask: ClaudeCodeCask?
    private(set) var release: ClaudeCodeRelease?
    /// A newer version in the other cask.
    private(set) var elsewhere: ClaudeCodeElsewhere?
    /// The output of the last `brew upgrade`.
    private(set) var log: [String] = []
    private(set) var checkedAt: Date?
    /// Why Kestrel cannot update this Claude Code (not from Homebrew, no `brew`), or nil.
    private(set) var unavailable: String?
    /// The version a finished upgrade installed.
    private(set) var upgradedTo: ClaudeVersion?

    var isBusy: Bool { phase == .checking || phase == .upgrading }

    /// Asks Homebrew what is installed and what is new.
    func check(claude: URL?) async {
        guard !isBusy else { return }
        guard let claude else {
            unavailable = String(localized: "Claude Code is niet gevonden.")
            return
        }
        guard let updater = ClaudeCodeUpdater.forClaude(claude) else {
            cask = nil
            release = nil
            elsewhere = nil
            unavailable = String(localized: "Deze Claude Code komt niet uit Homebrew. Werk hem bij zoals je hem hebt geïnstalleerd.")
            return
        }
        unavailable = nil
        cask = updater.cask
        phase = .checking
        do {
            let found = try await updater.check()
            elsewhere = await updater.newerElsewhere(than: found)
            release = found
            phase = .idle
        } catch {
            elsewhere = nil
            phase = .failed(error.localizedDescription)
        }
        checkedAt = Date()
    }

    /// `brew upgrade --cask`; true when it worked. Check Claude Code again afterwards.
    func upgrade(claude: URL?) async -> Bool {
        guard !isBusy, let claude, let updater = ClaudeCodeUpdater.forClaude(claude) else { return false }
        phase = .upgrading
        log = []
        upgradedTo = nil
        do {
            try await updater.upgrade { [weak self] line in
                Task { @MainActor in self?.append(line) }
            }
            upgradedTo = release?.available
            phase = .idle
            release = try? await updater.check()
            elsewhere = nil
            if let release { elsewhere = await updater.newerElsewhere(than: release) }
            checkedAt = Date()
            return true
        } catch {
            phase = .failed(error.localizedDescription)
            return false
        }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}
