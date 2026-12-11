import Foundation

/// Replaces the installed `Kestrel.app` once the running app has quit, keeps the old one in `previous/` and
/// opens the new one. The app cannot replace itself while it runs, so a small detached script does it
/// (PLAN, risico "De app vervangt zichzelf tijdens een update").
public struct AppSwap: Equatable, Sendable {
    /// The running app; the script waits until this process is gone.
    public var pid: Int32
    /// The installed bundle, e.g. `/Applications/Kestrel.app`.
    public var current: URL
    /// The bundle that takes its place: a fresh build, or a saved earlier version.
    public var replacement: URL
    public var previousDirectory: URL
    public var currentVersion: String
    /// Passed on to the reopened app (`KESTREL_SUPPORT_DIR`), so a trial run never touches the real data.
    public var supportDirectory: String?
    /// For tests: swap without opening the result.
    public var openAfterwards = true

    public init(
        pid: Int32, current: URL, replacement: URL, previousDirectory: URL, currentVersion: String,
        supportDirectory: String?, openAfterwards: Bool = true
    ) {
        self.pid = pid
        self.current = current
        self.replacement = replacement
        self.previousDirectory = previousDirectory
        self.currentVersion = currentVersion
        self.supportDirectory = supportDirectory
        self.openAfterwards = openAfterwards
    }

    public var arguments: [String] {
        [
            String(pid), current.path, replacement.path, previousDirectory.path, currentVersion,
            supportDirectory ?? "", openAfterwards ? "open" : "no-open",
        ]
    }

    /// Writes the script to `directory` and starts it without waiting; it outlives the app. Output goes to `log`.
    public func launch(scriptDirectory directory: URL, log: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("swap.sh")
        try Self.script.write(to: script, atomically: true, encoding: .utf8)
        fm.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        process.environment = ProcessEnvironment.base()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }

    /// The script. Arguments: pid, current app, replacement, previous folder, current version, support folder
    /// (may be empty), `open` or `no-open`. Every step that fails puts the old app back.
    public static let script = #"""
    #!/bin/bash
    # Kestrel: swap the app after it has quit. Started by Kestrel itself; see AppSwap.swift.
    set -u
    PID="$1"; CURRENT="$2"; REPLACEMENT="$3"; PREVIOUS="$4"; OLD_VERSION="$5"; SUPPORT="$6"; OPEN="$7"

    echo "$(date '+%F %T') wachten tot Kestrel ($PID) gestopt is"
    for _ in $(seq 1 1800); do
      kill -0 "$PID" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$PID" 2>/dev/null; then
      echo "Kestrel is na 3 minuten nog niet gestopt; er is niets gewisseld."
      exit 1
    fi

    reopen() {
      [ "$OPEN" = "open" ] || return 0
      if [ -n "$SUPPORT" ]; then
        open --env "KESTREL_SUPPORT_DIR=$SUPPORT" "$CURRENT"
      else
        open "$CURRENT"
      fi
    }

    if [ ! -d "$REPLACEMENT" ]; then
      echo "De nieuwe versie ($REPLACEMENT) ontbreekt; er is niets gewisseld."
      reopen
      exit 1
    fi

    mkdir -p "$PREVIOUS"
    SAVED="$PREVIOUS/Kestrel-$OLD_VERSION.app"
    if [ "$SAVED" = "$REPLACEMENT" ] || [ -e "$SAVED" ]; then
      SAVED="$PREVIOUS/Kestrel-$OLD_VERSION-$(date +%Y%m%d-%H%M%S).app"
    fi
    if [ -d "$CURRENT" ] && ! mv "$CURRENT" "$SAVED"; then
      echo "Kon $CURRENT niet verplaatsen; er is niets gewisseld."
      reopen
      exit 1
    fi
    if ! mv "$REPLACEMENT" "$CURRENT"; then
      echo "Kon de nieuwe versie niet neerzetten; de oude komt terug."
      [ -d "$SAVED" ] && mv "$SAVED" "$CURRENT"
      reopen
      exit 1
    fi
    touch "$CURRENT"
    echo "$(date '+%F %T') gewisseld naar de nieuwe versie"

    # No earlier versions are kept: the old app (and any that older versions of Kestrel kept here) goes.
    for old in "$PREVIOUS"/Kestrel-*.app; do [ -e "$old" ] && rm -rf "$old"; done
    rmdir "$PREVIOUS" 2>/dev/null || true

    reopen
    """#
}
