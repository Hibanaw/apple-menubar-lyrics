import XCTest
@testable import AppleMenubarLyrics

final class PronunciationTimingTests: XCTestCase {
    func testOneTokenPerCharacterTakesCharacterTiming() {
        let line = LyricLine(
            time: 10,
            text: "你好 世界",
            words: [
                LyricWord(text: "你", start: 10, end: 10.5),
                LyricWord(text: "好 ", start: 10.5, end: 11),
                LyricWord(text: "世", start: 11.2, end: 11.6),
                LyricWord(text: "界", start: 11.6, end: 12)
            ],
            transliteration: "nei hou sai gaai"
        )

        let words = KaraokeStatusTitleView.pronunciationWords(for: line)

        XCTAssertEqual(words.map(\.text), ["nei ", "hou ", "sai ", "gaai"])
        XCTAssertEqual(words.map(\.start), [10, 10.5, 11.2, 11.6])
        XCTAssertEqual(words.map(\.end), [10.5, 11, 11.6, 12])
    }

    func testMismatchedTokensShareTheSungSpanByLength() {
        let line = LyricLine(
            time: 0,
            text: "こんにちは",
            words: [
                LyricWord(text: "こん", start: 1, end: 2),
                LyricWord(text: "にち", start: 2, end: 3),
                LyricWord(text: "は", start: 3, end: 4)
            ],
            transliteration: "kon nichiwa"
        )

        let words = KaraokeStatusTitleView.pronunciationWords(for: line)

        XCTAssertEqual(words.map(\.text), ["kon ", "nichiwa"])
        XCTAssertEqual(words[0].start, 1, accuracy: 0.0001)
        XCTAssertEqual(words[0].end, 1.9, accuracy: 0.0001)
        XCTAssertEqual(words[1].start, 1.9, accuracy: 0.0001)
        XCTAssertEqual(words[1].end, 4, accuracy: 0.0001)
    }

    func testLinesWithoutWordTimingOrReadingGetNoTiming() {
        let untimed = LyricLine(time: 0, text: "你好", transliteration: "nei hou")
        let unread = LyricLine(time: 0, text: "你好", words: [LyricWord(text: "你好", start: 0, end: 1)])

        XCTAssertTrue(KaraokeStatusTitleView.pronunciationWords(for: untimed).isEmpty)
        XCTAssertTrue(KaraokeStatusTitleView.pronunciationWords(for: unread).isEmpty)
    }
}
