import CoreServices
import Foundation

/// Watches folders with FSEvents and calls back, at most once per `latency`, when something inside changed
/// (SPEC, "Live bijwerken").
public final class DirectoryWatcher: @unchecked Sendable {
    public let paths: [String]
    private let handler: @Sendable ([String]) -> Void
    private let queue = DispatchQueue(label: "kestrel.watcher")
    private var stream: FSEventStreamRef?
    private let ignored: [String]
    private let roots: Set<String>

    /// `ignoring`: path components whose changes do not count (for example `node_modules`).
    public init(
        paths: [String], latency: TimeInterval = 0.5, ignoring: [String] = ["node_modules", ".build", "DerivedData"],
        handler: @escaping @Sendable (_ changed: [String]) -> Void
    ) {
        self.paths = paths
        self.handler = handler
        self.ignored = ignoring
        self.roots = Set(paths.map(Self.trimmed))
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            watcher.deliver(Array(array.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency, flags)
        else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        stop()
    }

    /// Stops watching; no callback runs after this returns.
    public func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private static func trimmed(_ path: String) -> String {
        var copy = path
        while copy.count > 1, copy.hasSuffix("/") { copy.removeLast() }
        return copy
    }

    private func deliver(_ changed: [String]) {
        // The watched folders themselves only report their own creation or a move; what changes inside them comes
        // with its own path.
        let relevant = changed.filter { path in
            !roots.contains(Self.trimmed(path)) && !path.split(separator: "/").contains { ignored.contains(String($0)) }
        }
        guard !relevant.isEmpty else { return }
        handler(relevant)
    }
}
