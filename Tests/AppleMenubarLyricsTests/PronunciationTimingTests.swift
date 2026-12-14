import XCTest
@testable import AppleMenubarLyrics

final class PronunciationTimingTests: XCTestCase {
    func testOneTokenPerSungWordGoesUnderThatWord() {
        let line = LyricLine(
            time: 10,
            text: "你好 世界",
            words: [
                LyricWord(text: "你", start: 10, end: 10.5),
                LyricWord(text: "好", start: 10.5, end: 11),
                LyricWord(text: " ", start: 11, end: 11.2),
                LyricWord(text: "世", start: 11.2, end: 11.6),
                LyricWord(text: "界", start: 11.6, end: 12)
            ],
            transliteration: "nei hou sai gaai"
        )

        XCTAssertEqual(line.wordReadings?.readings, ["nei", "hou", nil, "sai", "gaai"])
    }

    func testMismatchedTokensAreShownWhole() {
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

        XCTAssertNil(line.wordReadings)
    }

    func testMultiCharacterWordsSplitIntoCharacters() {
        let line = LyricLine(
            time: 0,
            text: "自尊 常常",
            words: [
                LyricWord(text: "自尊 ", start: 0, end: 1),
                LyricWord(text: "常常", start: 1, end: 2)
            ],
            transliteration: "zi zun chang chang"
        )

        let aligned = line.wordReadings
        XCTAssertEqual(aligned?.words.map(\.text), ["自", "尊", " ", "常", "常"])
        XCTAssertEqual(aligned?.words.map(\.start), [0, 0.5, 1, 1, 1.5])
        XCTAssertEqual(aligned?.readings, ["zi", "zun", nil, "chang", "chang"])
    }

    func testLinesWithoutWordTimingOrReadingHaveNoWordReadings() {
        let untimed = LyricLine(time: 0, text: "你好", transliteration: "nei hou")
        let unread = LyricLine(time: 0, text: "你好", words: [LyricWord(text: "你好", start: 0, end: 1)])

        XCTAssertNil(untimed.wordReadings)
        XCTAssertNil(unread.wordReadings)
    }

    func testReadingsLineUpWithTheirWords() throws {
        let line = LyricLine(
            time: 0,
            text: "出嫁",
            words: [LyricWord(text: "出", start: 0, end: 1), LyricWord(text: "嫁", start: 1, end: 2)],
            transliteration: "chu jia"
        )
        let aligned = try XCTUnwrap(line.wordReadings)
        let rows = KaraokeAlignedRows.make(
            words: aligned.words,
            readings: aligned.readings,
            prefix: "",
            font: .systemFont(ofSize: 17, weight: .bold),
            readingFont: .systemFont(ofSize: 11, weight: .semibold)
        )

        let mainOffsets = rows.main.segments.map(\.offset)
        let readingOffsets = rows.reading.segments.map(\.offset)
        XCTAssertEqual(mainOffsets.count, 2)
        for (main, reading) in zip(mainOffsets, readingOffsets) {
            XCTAssertEqual(main, reading, accuracy: 0.5)
        }
    }

    // MARK: - Unaligned readings (laid out on their own row)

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

        let words = line.pronunciationWords

        XCTAssertEqual(words.map(\.text), ["nei ", "hou ", "sai ", "gaai"])
        XCTAssertEqual(words.map(\.start), [10, 10.5, 11.2, 11.6])
        XCTAssertEqual(words.map(\.end), [10.5, 11, 11.6, 12])
    }

    func testTokensForMultiCharacterWordsTakeEachCharactersShare() {
        let line = LyricLine(
            time: 0,
            text: "自尊",
            words: [LyricWord(text: "自尊", start: 0, end: 1)],
            transliteration: "zi zun"
        )

        XCTAssertEqual(line.pronunciationWords.map(\.start), [0, 0.5])
        XCTAssertEqual(line.pronunciationWords.map(\.end), [0.5, 1])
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

        let words = line.pronunciationWords

        XCTAssertEqual(words.map(\.text), ["kon ", "nichiwa"])
        XCTAssertEqual(words[0].start, 1, accuracy: 0.0001)
        XCTAssertEqual(words[0].end, 1.9, accuracy: 0.0001)
        XCTAssertEqual(words[1].start, 1.9, accuracy: 0.0001)
        XCTAssertEqual(words[1].end, 4, accuracy: 0.0001)
    }

    func testLinesWithoutWordTimingGetNoTimedReading() {
        let untimed = LyricLine(time: 0, text: "你好", transliteration: "nei hou")
        XCTAssertTrue(untimed.pronunciationWords.isEmpty)
    }
}
