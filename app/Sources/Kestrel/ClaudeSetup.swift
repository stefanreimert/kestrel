import AppKit
import IOKit.pwr_mgt
import Observation
import KestrelCore

/// What Kestrel knows about the user's `claude`: where it is, its version, the login and a test session.
@MainActor @Observable
final class ClaudeSetup {
    /// The path from Instellingen; nil means Homebrew's.
    var settingsPath: String?
    private(set) var executable: URL?
    private(set) var version: ClaudeVersion?
    private(set) var auth: ClaudeAuthStatus?
    private(set) var checked = false
    private(set) var checking = false
    private(set) var problem: String?
    private(set) var test: ClaudeCLI.TestRun?
    /// The version the test session ran with: after an update it says nothing about the new one.
    private(set) var testedVersion: ClaudeVersion?
    private(set) var testing = false

    /// Something needs the user: not found, not logged in, or older than tested.
    var needsAttention: Bool {
        checked && (executable == nil || auth?.loggedIn == false || isTooOld)
    }

    var isTooOld: Bool {
        version.map { $0 < ClaudeVersion.lowestTested } ?? false
    }

    /// "cask claude-code (stabiel)" when the binary comes from Homebrew.
    var channel: String? {
        guard let path = executable?.resolvingSymlinksInPath().path, path.contains("/Caskroom/") else { return nil }
        if path.contains("/Caskroom/claude-code@latest/") { return String(localized: "cask claude-code@latest (nieuwste)") }
        if path.contains("/Caskroom/claude-code/") { return String(localized: "cask claude-code (stabiel)") }
        return "Homebrew"
    }

    func check() async {
        checking = true
        defer {
            checking = false
            checked = true
        }
        problem = nil
        executable = ClaudeCLI.locate(override: settingsPath)
        guard let executable else {
            version = nil
            auth = nil
            return
        }
        let cli = ClaudeCLI(executable: executable)
        do {
            version = try await cli.version()
            auth = try await cli.authStatus()
            if auth == nil { problem = String(localized: "De inlogstatus kon niet worden gelezen.") }
        } catch {
            problem = error.localizedDescription
        }
    }

    func runTest() async {
        guard let executable, !testing else { return }
        testing = true
        defer { testing = false }
        testedVersion = version
        do {
            test = try await ClaudeCLI(executable: executable).testSession()
        } catch {
            test = ClaudeCLI.TestRun(succeeded: false, model: nil, duration: 0, message: error.localizedDescription)
        }
    }

    /// Opens Terminal with `claude`, so the user can log in there. Kestrel never sees the login.
    func openTerminalLogin() {
        let path = executable?.path ?? "claude"
        let script = "#!/bin/zsh\nexec '\(path.replacingOccurrences(of: "'", with: "'\\''"))'\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-claude-login.command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            problem = String(localized: "Terminal openen lukte niet: \(error.localizedDescription)")
            return
        }
        if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(file)
        }
    }
}

/// Keeps the Mac from sleeping on its own while agents work; the display may still sleep.
@MainActor
final class KeepAwake {
    private var assertion: IOPMAssertionID = 0
    private var active = false

    func set(_ on: Bool, reason: String) {
        guard on != active else { return }
        if on {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
            if result == kIOReturnSuccess {
                assertion = id
                active = true
            }
        } else {
            IOPMAssertionRelease(assertion)
            active = false
        }
    }
}
