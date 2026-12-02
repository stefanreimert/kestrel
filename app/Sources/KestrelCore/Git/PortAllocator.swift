import Darwin
import Foundation

/// Hands out dev-server ports from a repo's range.
public struct PortAllocator: Sendable {
    public var isFree: @Sendable (Int) -> Bool

    public init(isFree: @escaping @Sendable (Int) -> Bool = PortAllocator.canBind) {
        self.isFree = isFree
    }

    /// The first port in `range` that no worktree holds and that nothing on this Mac listens on.
    public func allocate(in range: ClosedRange<Int>, taken: Set<Int>) -> Int? {
        range.first { !taken.contains($0) && isFree($0) }
    }

    /// True when a TCP socket can bind to the port on all interfaces (nothing else is using it).
    public static func canBind(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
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
