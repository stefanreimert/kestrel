import Darwin
import Foundation

/// Where a dev server in its terminal tab is (Besluiten, *Dev-server per worktree*). The command is typed into a
/// shell, so an open tab says nothing: the server runs once something listens on its port, and has stopped once the
/// shell waits at its prompt again.
public struct DevServerWatch: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// The command was typed, and nothing listens on the port yet.
        case starting
        case running
        /// The command ended, by itself or with Ctrl-C.
        case stopped
    }

    /// Between two commands of `a && b` the shell is in front for a moment: only a longer wait is the end.
    static let idleLimit: TimeInterval = 2
    /// A shell that still reads the user's profile has not started the command yet.
    static let shellLimit: TimeInterval = 15
    /// After this long without a server, the user hears what may be wrong.
    static let slowLimit: TimeInterval = 30

    public private(set) var state: State = .starting
    /// Still starting after `slowLimit`: the command may not use `$PORT`.
    public private(set) var isSlow = false

    private var startingSince: Date
    private var idleSince: Date?
    private var wasBusy = false

    public init(startedAt: Date) {
        startingSince = startedAt
    }

    /// Whether the next `update` has to know if the port answers. A running server is left alone: some log every
    /// connection.
    public func needsPort(busy: Bool) -> Bool {
        state != .running || !busy
    }

    /// `busy`: a command runs in front of the shell. `listening`: the port answers.
    public mutating func update(busy: Bool, listening: Bool, at now: Date) {
        if busy {
            wasBusy = true
            idleSince = nil
        } else if idleSince == nil {
            idleSince = now
        }
        if listening {
            state = .running
        } else if busy {
            if state == .stopped {
                state = .starting
                startingSince = now
            }
        } else if let idleSince, now.timeIntervalSince(idleSince) >= (wasBusy ? Self.idleLimit : Self.shellLimit) {
            state = .stopped
        }
        isSlow = state == .starting && now.timeIntervalSince(startingSince) >= Self.slowLimit
    }
}

/// Whether a server answers on `localhost`, as the browser would find it.
public enum LocalPort {
    /// True when something accepts a connection on the port, over IPv4 or IPv6. Unlike `PortAllocator.canBind` this
    /// never holds the port itself, so it cannot get in the way of a server that is about to take it.
    public static func answers(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return answersIPv4(port) || answersIPv6(port)
    }

    private static func answersIPv4(_ port: Int) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        return withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connects(AF_INET, to: $0, length: socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func answersIPv6(_ port: Int) -> Bool {
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(UInt16(port).bigEndian)
        addr.sin6_addr = in6addr_loopback
        return withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connects(AF_INET6, to: $0, length: socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
    }

    /// Without blocking: on the loopback a connection is there or refused at once, but a server with a full queue
    /// would keep a blocking `connect` waiting.
    private static func connects(_ family: Int32, to address: UnsafePointer<sockaddr>, length: socklen_t) -> Bool {
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // An agent that starts right now must not inherit the connection and keep it open at the server.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        if connect(fd, address, length) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&event, 1, 250) == 1 else { return false }
        var failure: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0 && failure == 0
    }
}
