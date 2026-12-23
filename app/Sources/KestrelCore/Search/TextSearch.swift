import Foundation

/// Searching in a file that is on screen (Besluiten, *Klikbare bestanden*). What the file shows comes in texts: a plain
/// file is one, a markdown file has one per paragraph, list item and table cell.
public struct TextSearch: Sendable, Equatable {
    public struct Hit: Sendable, Equatable {
        /// Which of the texts it is in.
        public var text: Int
        /// In UTF-16, as text views count.
        public var range: NSRange

        public init(text: Int, range: NSRange) {
            self.text = text
            self.range = range
        }

        fileprivate func isBefore(_ other: Hit) -> Bool {
            (text, range.location) < (other.text, other.range.location)
        }
    }

    /// In reading order.
    public private(set) var hits: [Hit] = []
    /// The hit you are at; nil when there is none.
    public private(set) var index: Int?
    /// There are more hits than are kept.
    public private(set) var isCut = false

    public init() {}

    /// Finds `query` in `texts`, whatever the case and the accents. You start at the first hit from `start` on, or at the
    /// very first when nothing comes after it.
    public init(_ query: String, in texts: [String], from start: Hit? = nil, limit: Int = 10_000) {
        guard !query.isEmpty else { return }
        search: for (number, text) in texts.enumerated() {
            let text = text as NSString
            var rest = NSRange(location: 0, length: text.length)
            while rest.length > 0 {
                let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
                guard range.location != NSNotFound, range.length > 0 else { break }
                guard hits.count < limit else {
                    isCut = true
                    break search
                }
                hits.append(Hit(text: number, range: range))
                rest = NSRange(location: NSMaxRange(range), length: text.length - NSMaxRange(range))
            }
        }
        guard !hits.isEmpty else { return }
        index = start.flatMap { start in hits.firstIndex { !$0.isBefore(start) } } ?? 0
    }

    public var current: Hit? { index.map { hits[$0] } }

    /// The hits in one of the texts.
    public func hits(in text: Int) -> ArraySlice<Hit> {
        let start = firstIndex(from: text)
        return hits[start..<firstIndex(from: text + 1)]
    }

    /// After the last hit comes the first again.
    public mutating func next() { move(by: 1) }

    public mutating func previous() { move(by: -1) }

    private mutating func move(by step: Int) {
        guard let index else { return }
        self.index = (index + step + hits.count) % hits.count
    }

    /// The first hit in `text` or a later one. By halves, because every text on screen asks for its hits.
    private func firstIndex(from text: Int) -> Int {
        var low = 0
        var high = hits.count
        while low < high {
            let middle = (low + high) / 2
            if hits[middle].text < text { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
