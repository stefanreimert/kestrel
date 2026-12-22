import Darwin
import Foundation

/// The visible rows of a terminal, to read the text under a click.
public struct TerminalRows: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public var text: String
        /// The row goes on with the one above: the line did not fit.
        public var isWrapped: Bool
        /// Per cell: 2 for a wide character and 0 for the cell after it.
        public var cellWidths: [Int]

        public init(text: String, isWrapped: Bool, cellWidths: [Int]) {
            self.text = text
            self.isWrapped = isWrapped
            self.cellWidths = cellWidths
        }
    }

    public var rows: [Row]

    public init(_ rows: [Row]) {
        self.rows = rows
    }

    /// The whole line at a cell, also when it covers several rows, and the place of the cell in it. Nil past the text.
    public func line(row: Int, column: Int) -> (text: String, index: String.Index)? {
        guard rows.indices.contains(row), let offset = offset(of: column, in: rows[row]) else { return nil }
        var first = row
        while first > 0, rows[first].isWrapped { first -= 1 }
        var last = row
        while last + 1 < rows.count, rows[last + 1].isWrapped { last += 1 }
        let text = rows[first...last].map(\.text).joined()
        let before = rows[first..<row].reduce(0) { $0 + $1.text.count }
        guard let index = text.index(text.startIndex, offsetBy: before + offset, limitedBy: text.endIndex),
              index < text.endIndex else { return nil }
        return (text, index)
    }

    private func offset(of column: Int, in row: Row) -> Int? {
        guard column >= 0 else { return nil }
        var cell = 0
        for offset in 0..<row.text.count {
            cell += row.cellWidths.indices.contains(cell) ? max(1, row.cellWidths[cell]) : 1
            if column < cell { return offset }
        }
        return nil
    }
}

public enum ProcessFolder {
    /// The folder a process of the user works in now, such as a shell after `cd`; nil when it is gone.
    public static func current(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
