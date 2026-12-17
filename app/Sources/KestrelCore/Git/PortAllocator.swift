import Darwin
import Foundation

/// Hands out dev-server ports from a repo's range.
public struct PortAllocator: Sendable {
    public var isFree: @Sendable (Int) -> Bool
    /// A free port the system picks, for when a repo's range is full.
    public var systemPort: @Sendable () -> Int?

    public init(
        isFree: @escaping @Sendable (Int) -> Bool = PortAllocator.canBind,
        systemPort: @escaping @Sendable () -> Int? = PortAllocator.systemPort
    ) {
        self.isFree = isFree
        self.systemPort = systemPort
    }

    /// The first port in `range` that no worktree holds and that nothing on this Mac listens on.
    public func allocate(in range: ClosedRange<Int>, taken: Set<Int>) -> Int? {
        range.first { !taken.contains($0) && isFree($0) }
    }

    /// The port for a dev server that is about to start (Besluiten, *Dev-server per worktree*): the worktree's own
    /// when nothing listens on it, else the first free one in `range` that no other worktree holds, else one the
    /// system picks.
    public func portToStart(current: Int?, in range: ClosedRange<Int>, taken: Set<Int>) -> Int? {
        if let current, isFree(current) { return current }
        return allocate(in: range, taken: taken) ?? systemPort()
    }

    /// True when nothing listens on the port, over IPv4 or IPv6: a TCP socket can bind to it on all interfaces of
    /// both. A server on `::1` alone (as Vite starts on macOS) does not stop an IPv4 bind.
    public static func canBind(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return canBindIPv4(port) && canBindIPv6(port)
    }

    private static func canBindIPv4(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// Without IPv6 on this Mac, nothing can listen there: free.
    private static func canBindIPv6(_ port: Int) -> Bool {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var only: Int32 = 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(UInt16(port).bigEndian)
        addr.sin6_addr = in6addr_any
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        return result == 0
    }

    /// A port the system hands out for an IPv4 socket on port 0 that is also free over IPv6.
    public static func systemPort() -> Int? {
        for _ in 0..<5 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 && getsockname(fd, $0, &length) == 0
                }
            }
            close(fd)
            guard bound else { return nil }
            let port = Int(UInt16(bigEndian: addr.sin_port))
            if port > 0, canBind(port) { return port }
        }
        return nil
    }

    /// A suggested range for a newly linked repo: the first block of ten from 3001 that overlaps no other repo.
    public static func suggestRange(existing: [ClosedRange<Int>], start: Int = 3001, size: Int = 10) -> ClosedRange<Int> {
        var lower = start
        while true {
            let candidate = lower...(lower + size - 1)
            if !existing.contains(where: { $0.overlaps(candidate) }) { return candidate }
            lower += size
        }
    }
}
