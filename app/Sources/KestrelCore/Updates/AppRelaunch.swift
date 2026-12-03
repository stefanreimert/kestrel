import Foundation

/// Opens the app again once it has quit, for a change macOS only reads at launch, such as the language
/// (Instellingen › Algemeen › Taal). Quitting goes the normal way: sessions stop with SIGINT and resume after the
/// restart.
public struct AppRelaunch: Equatable, Sendable {
    /// The running app; the script waits until this process is gone.
    public var pid: Int32
    public var app: URL
    /// Passed on to the reopened app (`KESTREL_SUPPORT_DIR`), so a trial run never touches the real data.
    public var supportDirectory: String?
    /// The program that opens the app; replaced in tests.
    public var opener = "/usr/bin/open"

    public init(pid: Int32, app: URL, supportDirectory: String?, opener: String = "/usr/bin/open") {
        self.pid = pid
        self.app = app
        self.supportDirectory = supportDirectory
        self.opener = opener
    }

    public var arguments: [String] {
        [String(pid), app.path, supportDirectory ?? "", opener]
    }

    /// Starts the script without waiting; it outlives the app. The values go in as arguments, never into the script.
    public func launch() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", Self.script, "kestrel-relaunch"] + arguments
        process.environment = ProcessEnvironment.base()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Arguments: pid, app, support folder (may be empty), opener. Gives up when the app has not quit after
    /// 3 minutes.
    public static let script = #"""
    PID="$1"; APP="$2"; SUPPORT="$3"; OPENER="$4"
    for _ in $(seq 1 1800); do
      kill -0 "$PID" 2>/dev/null || break
      sleep 0.1
    done
    kill -0 "$PID" 2>/dev/null && exit 1
    if [ -n "$SUPPORT" ]; then
      exec "$OPENER" --env "KESTREL_SUPPORT_DIR=$SUPPORT" "$APP"
    else
      exec "$OPENER" "$APP"
    fi
    """#
}
