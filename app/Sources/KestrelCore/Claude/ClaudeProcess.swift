import Darwin
import Foundation

/// One running `claude` process: lines from stdout and stderr come out as a stream, messages go in on stdin.
///
/// Stopping is SIGINT (and only after a grace period SIGKILL); never SIGTERM, because then the turn stays half
/// done without a `result` (NOTES, "Onderbreken en stoppen").
public final class ClaudeProcess: @unchecked Sendable {
    public enum Output: Sendable, Equatable {
        case stdout(String)
        case stderr(String)
        /// Always the last element; the stream finishes after it.
        case exited(Int32)
    }

    public let config: LaunchConfig
    public let output: AsyncStream<Output>

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let continuation: AsyncStream<Output>.Continuation
    private let lock = NSLock()
    private var pendingOut = Data()
    private var pendingErr = Data()
    private var stdoutClosed = false
    private var exitStatus: Int32?
    private var finished = false
    private var stdinClosed = false

    public init(config: LaunchConfig) {
        self.config = config
        (output, continuation) = AsyncStream<Output>.makeStream(bufferingPolicy: .unbounded)
        Self.ignoreSIGPIPE
    }

    /// Writing to a pipe whose reader is gone must give an error, not kill the app.
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    public var processIdentifier: Int32 { process.processIdentifier }

    public var isRunning: Bool { process.isRunning }

    public func start() throws {
        guard stdinPipe.isOpen, stdoutPipe.isOpen, stderrPipe.isOpen else {
            continuation.finish()
            throw ProcessLaunchError.tooManyOpenFiles
        }
        process.executableURL = config.executable
        process.arguments = config.arguments
        process.environment = config.environment
        process.currentDirectoryURL = config.workingDirectory
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.stdoutEnded()
            } else {
                self.received(data, stderr: false)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self.received(data, stderr: true)
            }
        }
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            self.terminated(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
    }

    /// Writes one line (which must end with a newline) to stdin.
    public func write(_ line: String) throws {
        let closed = lock.withLock { stdinClosed }
        guard !closed, process.isRunning else { throw ClaudeProcessError.notRunning }
        try stdinPipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))
    }

    /// Closing stdin ends the process cleanly after the current turn.
    public func closeStdin() {
        let shouldClose = lock.withLock { () -> Bool in
            guard !stdinClosed else { return false }
            stdinClosed = true
            return true
        }
        if shouldClose { try? stdinPipe.fileHandleForWriting.close() }
    }

    /// Sends SIGINT; when the process is still there after `grace`, SIGKILL.
    public func stop(grace: Duration = .seconds(8)) {
        guard process.isRunning else { return }
        process.interrupt()
        let pid = process.processIdentifier
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, self.process.isRunning, self.process.processIdentifier == pid else { return }
            kill(pid, SIGKILL)
        }
    }

    // MARK: Output

    private func received(_ data: Data, stderr: Bool) {
        let lines = lock.withLock { () -> [String] in
            if stderr {
                pendingErr.append(data)
                return Self.takeLines(&pendingErr)
            }
            pendingOut.append(data)
            return Self.takeLines(&pendingOut)
        }
        for line in lines where !line.isEmpty {
            continuation.yield(stderr ? .stderr(line) : .stdout(line))
        }
    }

    private func stdoutEnded() {
        let ready = lock.withLock { () -> Bool in
            stdoutClosed = true
            return exitStatus != nil
        }
        if ready { finish() }
    }

    private func terminated(_ status: Int32) {
        let ready = lock.withLock { () -> Bool in
            exitStatus = status
            stdinClosed = true
            return stdoutClosed
        }
        if ready {
            finish()
        } else {
            // A child that keeps stdout open must not hold us up.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.finish()
            }
        }
    }

    private func finish() {
        let result = lock.withLock { () -> (Int32, [String], [String])? in
            guard !finished, let status = exitStatus else { return nil }
            finished = true
            let out = pendingOut.isEmpty ? [] : [String(decoding: pendingOut, as: UTF8.self)]
            let err = pendingErr.isEmpty ? [] : [String(decoding: pendingErr, as: UTF8.self)]
            pendingOut.removeAll()
            pendingErr.removeAll()
            return (status, out, err)
        }
        guard let (status, out, err) = result else { return }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        for line in out where !line.isEmpty { continuation.yield(.stdout(line)) }
        for line in err where !line.isEmpty { continuation.yield(.stderr(line)) }
        continuation.yield(.exited(status))
        continuation.finish()
    }

    private static func takeLines(_ buffer: inout Data) -> [String] {
        var lines: [String] = []
        while let index = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            var line = String(decoding: buffer[buffer.startIndex..<index], as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            lines.append(line)
            buffer.removeSubrange(buffer.startIndex...index)
        }
        return lines
    }
}

public enum ClaudeProcessError: Error, LocalizedError {
    case notRunning

    public var errorDescription: String? {
        switch self {
        case .notRunning: localized("Het claude-proces draait niet meer.")
        }
    }
}
