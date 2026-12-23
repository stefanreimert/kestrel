import Foundation

public struct CommandResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    /// True when the run hit its timeout and was interrupted.
    public var timedOut: Bool = false

    public var succeeded: Bool { exitCode == 0 && !timedOut }

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public enum OutputChannel: Sendable {
    case stdout, stderr
}

public enum ProcessLaunchError: Error, LocalizedError {
    /// The app has no file descriptors left for the pipes of another process.
    case tooManyOpenFiles

    public var errorDescription: String? {
        switch self {
        case .tooManyOpenFiles: localized("Kestrel heeft te veel bestanden open om nog een programma te starten. Probeer het zo opnieuw.")
        }
    }
}

extension Pipe {
    /// Whether the pipe was really made. Out of file descriptors, `Pipe()` does not fail: both ends are descriptor 0.
    /// A process started with such a pipe throws "Bad file descriptor", or runs and its output is lost with exit code 0.
    var isOpen: Bool { fileHandleForReading.fileDescriptor != fileHandleForWriting.fileDescriptor }
}

/// Runs a program with an argument list (never through a shell string) and collects its output.
public struct ProcessRunner: Sendable {
    public init() {}

    /// Runs `executable` with `arguments` and waits for it to exit.
    ///
    /// - Parameters:
    ///   - input: what the process reads on stdin; without it stdin is empty.
    ///   - timeout: after this long the process gets SIGINT, and after `grace` SIGKILL.
    ///   - onLine: called for each complete output line, in order per channel.
    /// Cancelling the task sends SIGINT.
    public func run(
        _ executable: URL,
        _ arguments: [String],
        cwd: URL? = nil,
        environment: [String: String],
        input: String? = nil,
        timeout: Duration? = nil,
        grace: Duration = .seconds(5),
        onLine: (@Sendable (OutputChannel, String) -> Void)? = nil
    ) async throws -> CommandResult {
        let box = ProcessBox()
        let process = box.process
        process.executableURL = executable
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        process.environment = environment
        let inPipe = input.map { _ in Pipe() }
        let outPipe = Pipe()
        let errPipe = Pipe()
        guard outPipe.isOpen, errPipe.isOpen, inPipe?.isOpen ?? true else { throw ProcessLaunchError.tooManyOpenFiles }
        process.standardInput = inPipe ?? FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let state = RunState(onLine: onLine)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandResult, Error>) in
                state.setContinuation(continuation)
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        state.endOfFile(.stdout)
                    } else {
                        state.append(data, .stdout)
                    }
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        state.endOfFile(.stderr)
                    } else {
                        state.append(data, .stderr)
                    }
                }
                process.terminationHandler = { finished in
                    state.terminated(finished.terminationStatus)
                    // A child that keeps the pipes open (a server started in the background) must not
                    // block us: finish after a short grace period even without end-of-file.
                    state.cancelWhenComplete(Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        state.finishNow()
                    })
                }
                do {
                    try process.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    state.fail(error)
                    return
                }
                if let input, let inPipe { Self.write(input, to: inPipe.fileHandleForWriting) }
                if let timeout {
                    state.cancelWhenComplete(Task {
                        try? await Task.sleep(for: timeout)
                        guard !Task.isCancelled, box.process.isRunning else { return }
                        state.markTimedOut()
                        box.process.interrupt()
                        try? await Task.sleep(for: grace)
                        if !Task.isCancelled, box.process.isRunning { kill(box.process.processIdentifier, SIGKILL) }
                    })
                }
            }
        } onCancel: {
            if box.process.isRunning { box.process.interrupt() }
        }
    }

    /// Writes all of `input` and closes the pipe, on another thread: a program that does not read would hold this one.
    private static func write(_ input: String, to handle: FileHandle) {
        // A program that stopped reading gives an error here, not a signal that ends the app.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async {
            try? handle.write(contentsOf: Data(input.utf8))
            try? handle.close()
        }
    }
}

/// Lets the non-Sendable `Process` cross into the cancellation and timeout closures.
private final class ProcessBox: @unchecked Sendable {
    let process = Process()
}

/// Collects output and resumes the continuation exactly once.
private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    private let onLine: (@Sendable (OutputChannel, String) -> Void)?
    private var continuation: CheckedContinuation<CommandResult, Error>?
    private var stdout = Data()
    private var stderr = Data()
    private var pendingOut = Data()
    private var pendingErr = Data()
    private var eofOut = false
    private var eofErr = false
    private var exitCode: Int32?
    private var timedOut = false
    private var done = false
    private var timers: [Task<Void, Never>] = []

    /// The process is gone and both pipes are at their end. Only read with the lock held.
    private var isComplete: Bool { exitCode != nil && eofOut && eofErr }

    init(onLine: (@Sendable (OutputChannel, String) -> Void)?) {
        self.onLine = onLine
    }

    func setContinuation(_ c: CheckedContinuation<CommandResult, Error>) {
        lock.withLock { continuation = c }
    }

    func append(_ data: Data, _ channel: OutputChannel) {
        var lines: [String] = []
        lock.withLock {
            guard !done else { return }
            switch channel {
            case .stdout:
                stdout.append(data)
                pendingOut.append(data)
                lines = Self.takeLines(&pendingOut)
            case .stderr:
                stderr.append(data)
                pendingErr.append(data)
                lines = Self.takeLines(&pendingErr)
            }
        }
        if let onLine { for line in lines { onLine(channel, line) } }
    }

    func endOfFile(_ channel: OutputChannel) {
        let ready = lock.withLock { () -> Bool in
            switch channel {
            case .stdout: eofOut = true
            case .stderr: eofErr = true
            }
            return isComplete
        }
        if ready { complete() }
    }

    func terminated(_ status: Int32) {
        let ready = lock.withLock { () -> Bool in
            exitCode = status
            return isComplete
        }
        if ready { complete() }
    }

    /// Cancels `timer` once the run is complete. A sleeping timer holds the process and its pipes, so without this
    /// every `git` call kept two file descriptors until its timeout, minutes after it was done, and a busy app ran out
    /// of them. A child that still has the pipes (a server started in the background) keeps them until the timeout.
    func cancelWhenComplete(_ timer: Task<Void, Never>) {
        let complete = lock.withLock { () -> Bool in
            if !isComplete { timers.append(timer) }
            return isComplete
        }
        if complete { timer.cancel() }
    }

    private func complete() {
        finishNow()
        let timers = lock.withLock { () -> [Task<Void, Never>] in
            defer { self.timers = [] }
            return self.timers
        }
        for timer in timers { timer.cancel() }
    }

    func markTimedOut() {
        lock.withLock { timedOut = true }
    }

    func fail(_ error: Error) {
        let c = lock.withLock { () -> CheckedContinuation<CommandResult, Error>? in
            guard !done else { return nil }
            done = true
            defer { continuation = nil }
            return continuation
        }
        c?.resume(throwing: error)
    }

    func finishNow() {
        var trailing: [(OutputChannel, String)] = []
        let result = lock.withLock { () -> (CheckedContinuation<CommandResult, Error>, CommandResult)? in
            guard !done, let code = exitCode, let c = continuation else { return nil }
            done = true
            continuation = nil
            if !pendingOut.isEmpty { trailing.append((.stdout, String(decoding: pendingOut, as: UTF8.self))) }
            if !pendingErr.isEmpty { trailing.append((.stderr, String(decoding: pendingErr, as: UTF8.self))) }
            let r = CommandResult(
                exitCode: code,
                stdout: String(decoding: stdout, as: UTF8.self),
                stderr: String(decoding: stderr, as: UTF8.self),
                timedOut: timedOut)
            return (c, r)
        }
        guard let (c, r) = result else { return }
        if let onLine { for (channel, line) in trailing { onLine(channel, line) } }
        c.resume(returning: r)
    }

    private static func takeLines(_ buffer: inout Data) -> [String] {
        var lines: [String] = []
        while let index = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let lineData = buffer[buffer.startIndex..<index]
            var line = String(decoding: lineData, as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            lines.append(line)
            buffer.removeSubrange(buffer.startIndex...index)
        }
        return lines
    }
}
