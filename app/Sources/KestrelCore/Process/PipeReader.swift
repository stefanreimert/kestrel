import Foundation

/// Reads the output of a program as it comes, and at the end also what is still in the pipe.
///
/// `readabilityHandler` runs when the system gets to it. On a busy Mac that can be long after the program ended, and
/// who then stops reading loses the last part without noticing.
final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let onData: @Sendable (Data) -> Void
    private let onEnd: @Sendable () -> Void
    /// Held while a part is read and passed on, so the parts keep their order. Recursive: `onEnd` may call `finish`.
    private let lock = NSRecursiveLock()
    private var ended = false

    /// `onEnd`: every program that could write to the pipe has closed it.
    init(_ pipe: Pipe, onData: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable () -> Void = {}) {
        handle = pipe.fileHandleForReading
        self.onData = onData
        self.onEnd = onEnd
        // Only for this end; the program writes as always.
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    }

    func start() {
        handle.readabilityHandler = { [weak self] _ in _ = self?.readPart() }
    }

    /// Stops, after reading what is there now. Once a program has ended, that is all it wrote. A program it left behind
    /// can go on writing: a pipe holds 64 KB, so more than that is not from before.
    func finish() {
        handle.readabilityHandler = nil
        var left = Self.pipeSize
        while left > 0, let count = readPart() { left -= count }
    }

    func cancel() { handle.readabilityHandler = nil }

    private static let pipeSize = 65_536

    /// How much it read; nil when there is nothing now, or never will be.
    private func readPart() -> Int? {
        lock.withLock {
            guard !ended else { return nil }
            var buffer = Data(count: Self.pipeSize)
            let count = buffer.withUnsafeMutableBytes { read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                onData(buffer.prefix(count))
                return count
            }
            if count < 0, [EAGAIN, EINTR].contains(errno) { return nil }
            ended = true
            handle.readabilityHandler = nil
            onEnd()
            return nil
        }
    }
}
