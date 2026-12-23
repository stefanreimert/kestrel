import Foundation
import Testing
@testable import KestrelCore

@Suite struct TextSearchTests {
    private func found(_ search: TextSearch, in texts: [String]) -> [String] {
        search.hits.map { (texts[$0.text] as NSString).substring(with: $0.range) }
    }

    @Test func findsEveryHitWhateverTheCaseAndTheAccents() {
        let texts = ["Café en cafe", "niets", "CAFÉ 👩‍👩‍👧 café"]
        let search = TextSearch("cafe", in: texts)
        #expect(found(search, in: texts) == ["Café", "cafe", "CAFÉ", "café"])
        #expect(search.hits.map(\.text) == [0, 0, 2, 2])
        #expect(search.index == 0)
        #expect(!search.isCut)
    }

    @Test func nothingToFindHasNoCurrentHit() {
        for var search in [TextSearch("", in: ["tekst"]), TextSearch("x", in: ["tekst"]), TextSearch("x", in: [""]), TextSearch("x", in: [])] {
            search.next()
            search.previous()
            #expect(search.hits.isEmpty)
            #expect(search.current == nil)
        }
    }

    @Test func hitsDoNotOverlap() {
        #expect(TextSearch("aa", in: ["aaaaa"]).hits.map(\.range.location) == [0, 2])
    }

    @Test func goesRoundInBothDirections() {
        var search = TextSearch("a", in: ["a a", "a"])
        search.previous()
        #expect(search.index == 2)
        search.next()
        #expect(search.index == 0)
        search.next()
        #expect(search.current == TextSearch.Hit(text: 0, range: NSRange(location: 2, length: 1)))
    }

    @Test func startsAtTheFirstHitFromAPlaceOn() {
        let texts = ["let a", "let b\nlet c"]
        func start(_ text: Int, _ location: Int) -> Int? {
            TextSearch("let", in: texts, from: .init(text: text, range: NSRange(location: location, length: 0))).index
        }
        #expect(start(0, 0) == 0)
        #expect(start(0, 1) == 1)
        #expect(start(1, 1) == 2)
        // Nothing after it: from the top again.
        #expect(start(1, 7) == 0)
    }

    @Test func givesTheHitsOfOneText() {
        let search = TextSearch("a", in: ["a a", "b", "a", "b"])
        #expect(search.hits(in: 0).count == 2)
        #expect(search.hits(in: 1).isEmpty)
        #expect(search.hits(in: 2).map(\.text) == [2])
        #expect(search.hits(in: 3).isEmpty)
        #expect(search.hits(in: 9).isEmpty)
    }

    @Test func stopsAtTheLimit() {
        let search = TextSearch("a", in: ["aaa", "aaa"], limit: 4)
        #expect(search.hits.count == 4)
        #expect(search.isCut)
        #expect(!TextSearch("a", in: ["aaa", "a"], limit: 4).isCut)
    }

    // MARK: Markdown

    private let document = """
        # Een **kop**

        Tekst met `code` en een [link](https://example.com/verborgen).

        ---

        - een
          - twee
        - drie

        | A | B |
        |---|---|
        | c | *d* |

        > Citaat
        >
        > 1. in het citaat

        ```swift
        let a = **1**
        ```
        """

    @Test func markdownIsSearchedAsItIsShown() {
        let file = MarkdownFile(document)
        #expect(file.shownTexts == [
            "Een kop", "Tekst met code en een link.", "een", "twee", "drie", "A", "B", "c", "d", "Citaat", "in het citaat",
            "let a = **1**",
        ])
        #expect(TextSearch("verborgen", in: file.shownTexts).hits.isEmpty)
        #expect(TextSearch("een kop", in: file.shownTexts).hits.count == 1)
    }

    /// The views number their texts with `firstTexts` and `textCount`; the search with `shownTexts`.
    @Test func everyBlockKnowsWhereItsTextsStart() {
        let file = MarkdownFile(document)
        for (block, first) in zip(file.blocks, file.firstTexts) {
            #expect(block.textCount == block.shownTexts.count)
            #expect(Array(file.shownTexts[first..<(first + block.textCount)]) == block.shownTexts)
            for text in first..<(first + block.textCount) {
                #expect(file.block(ofText: text).map { file.blocks[$0] } == block)
            }
        }
        #expect(MarkdownFile("").block(ofText: 0) == nil)
    }
}
