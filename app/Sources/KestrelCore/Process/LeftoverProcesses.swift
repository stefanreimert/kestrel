import AppKit
import Darwin

/// Finds and stops what a session started and left running when its `claude` process ended (Besluiten,
/// *Achterblijvende processen*).
///
/// On SIGINT the CLI stops its MCP servers and background commands itself, but not what was detached from it
/// (`nohup … &`), nor the browser of an MCP server that does not close it (NOTES, "Wat er achterblijft na stoppen").
/// There are two ways to know that a process is the session's:
///
/// - it was under the `claude` process just before that was stopped (`descendants(of:)`);
/// - it lost its parent and has `marker` with the session's id in its environment. macOS hides the environment of
///   its own programs; a shell counts when something under it has the marker. It also hides that of Chrome, which is
///   only found the first way, or under a process that has the marker.
///
/// Never an app of the user. `open` gives an app the environment of the caller, so a browser or editor that an agent
/// opened has the marker too, perhaps with unsaved work.
public struct LeftoverProcesses: Sendable {
    /// In the environment of every `claude` process, with the Claude session id; its children inherit it.
    public static let marker = "KESTREL_SESSION_ID"

    /// A process id with its start time, because macOS uses ids again.
    public struct Identity: Hashable, Sendable {
        let pid: pid_t
        let seconds: Int
        let microseconds: Int32
    }

    /// One running process of the user.
    struct Running: Sendable {
        var identity: Identity
        var parent: pid_t
        var name: String

        var pid: pid_t { identity.pid }
    }

    /// What a process was started with, as far as this needs it; the rest of its environment is never kept.
    struct Launch: Sendable, Equatable {
        var path: String
        /// False when macOS does not show the environment.
        var showsEnvironment: Bool
        var sessionId: String?
        /// Started by launchd, such as an app opened with `open`, or an app in the Dock.
        var isApp: Bool
    }

    /// How long a process gets after SIGTERM before SIGKILL.
    public var grace: Duration

    public init(grace: Duration = .seconds(3)) {
        self.grace = grace
    }

    /// Everything under `pid` now, for `stop` after `pid` ended.
    public static func descendants(of pid: pid_t) -> Set<Identity> {
        guard pid > 0 else { return [] }
        let children = Dictionary(grouping: running(), by: \.parent)
        return Set(tree(below: pid, children: children).map(\.identity))
    }

    /// Stops what is left of the sessions with these Claude ids and of `remembered`, with what runs under it.
    /// Returns the names of what it stopped, without what ran under that.
    ///
    /// SIGTERM, not SIGINT: a shell lets what it starts with `&` ignore SIGINT. Only a `claude` gets SIGINT, as
    /// everywhere in Kestrel.
    @discardableResult
    public func stop(sessionIds: Set<String>, remembered: Set<Identity> = []) async -> [String] {
        let found = Self.leftovers(
            sessionIds: sessionIds, remembered: remembered, running: Self.running(), own: getpid(), launch: Self.launch)
        guard !found.isEmpty else { return [] }
        for process in found { kill(process.pid, process.name == "claude" ? SIGINT : SIGTERM) }

        let wanted = Set(found.map(\.identity))
        func left() -> [Running] { Self.running().filter { wanted.contains($0.identity) } }
        let deadline = ContinuousClock.now + grace
        while !left().isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        for process in left() { kill(process.pid, SIGKILL) }
        let pids = Set(found.map(\.pid))
        return Set(found.filter { !pids.contains($0.parent) }.map(\.name)).sorted()
    }

    // MARK: Finding

    /// The leftovers among `running`, parents before their children, so nothing is started again on the way.
    static func leftovers(
        sessionIds: Set<String>, remembered: Set<Identity>, running: [Running], own: pid_t,
        launch: (pid_t) -> Launch?
    ) -> [Running] {
        let children = Dictionary(grouping: running, by: \.parent)

        func isOfSession(_ process: Running) -> Bool {
            guard process.pid != own, let start = launch(process.pid), !start.isApp else { return false }
            if start.showsEnvironment { return start.sessionId.map(sessionIds.contains) ?? false }
            // A shell or script whose environment macOS hides: what it started tells.
            guard start.path.hasPrefix("/bin/") || start.path.hasPrefix("/usr/bin/") else { return false }
            return (children[process.pid] ?? []).contains(where: isOfSession)
        }

        var found: [Running] = []
        var seen: Set<pid_t> = [own]
        for process in running where process.pid != own {
            // Only without a parent: what still hangs under a program belongs to that program, such as the same
            // session resumed in a terminal.
            guard remembered.contains(process.identity) || (process.parent == 1 && isOfSession(process)) else { continue }
            for member in [process] + tree(below: process.pid, children: children, except: own)
            where seen.insert(member.pid).inserted {
                found.append(member)
            }
        }
        return found
    }

    /// Everything under `pid`, nearest first, without `except` and what is under that.
    private static func tree(below pid: pid_t, children: [pid_t: [Running]], except: pid_t? = nil) -> [Running] {
        var result: [Running] = []
        var level = children[pid] ?? []
        while !level.isEmpty {
            level.removeAll { $0.pid == except }
            result += level
            level = level.flatMap { children[$0.pid] ?? [] }
        }
        return result
    }

    // MARK: Asking macOS

    /// The user's running processes.
    static func running() -> [Running] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0 else { return [] }
        // Room for what starts between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, UInt32(name.count), &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).compactMap { info in
            let process = info.kp_proc
            guard process.p_pid > 1, Int32(process.p_stat) != SZOMB else { return nil }
            let started = process.p_un.__p_starttime
            let name = withUnsafeBytes(of: process.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return Running(
                identity: Identity(pid: process.p_pid, seconds: started.tv_sec, microseconds: started.tv_usec),
                parent: info.kp_eproc.e_ppid, name: name)
        }
    }

    /// What `pid` was started with; nil when it is gone or not the user's.
    static func launch(of pid: pid_t) -> Launch? {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, UInt32(name.count), &bytes, &size, nil, 0) == 0 else { return nil }
        guard var launch = parse(bytes.prefix(size)) else { return nil }
        if launch.sessionId != nil, !launch.isApp {
            launch.isApp = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
        }
        return launch
    }

    /// Reads `KERN_PROCARGS2`: the number of arguments, the program's path, the arguments and the environment, each
    /// ending in a zero byte.
    static func parse(_ bytes: ArraySlice<UInt8>) -> Launch? {
        let countSize = MemoryLayout<Int32>.size
        guard bytes.count > countSize else { return nil }
        let count = bytes.prefix(countSize).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var rest = bytes.dropFirst(countSize)
        func next() -> ArraySlice<UInt8>? {
            guard !rest.isEmpty else { return nil }
            let text = rest.prefix { $0 != 0 }
            rest = rest.dropFirst(text.count + 1)
            return text
        }
        guard let path = next() else { return nil }
        rest = rest.drop { $0 == 0 }
        for _ in 0..<max(0, count) { _ = next() }

        var result = Launch(
            path: String(decoding: path, as: UTF8.self), showsEnvironment: false, sessionId: nil, isApp: false)
        let session = Array("\(marker)=".utf8)
        // launchd sets it; Kestrel does not pass it on to `claude`.
        let service = Array("XPC_SERVICE_NAME=".utf8)
        while let variable = next(), !variable.isEmpty {
            result.showsEnvironment = true
            if variable.starts(with: session) {
                result.sessionId = String(decoding: variable.dropFirst(session.count), as: UTF8.self)
            } else if variable.starts(with: service) {
                result.isApp = true
            }
        }
        return result
    }
}
