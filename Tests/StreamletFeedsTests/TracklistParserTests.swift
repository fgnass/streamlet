import XCTest
@testable import StreamletFeeds

final class TracklistParserTests: XCTestCase {
    func testTimestampLines() {
        let text = """
        Enjoy the set!
        00:00 kryptogram - How Long Have You Been Away? (Extended Mix)
        04:25 Monkey Safari & DJ Island - Sometimes
        1:03:42 Audiojack - Play With My Mind (Original Mix)
        https://open.spotify.com/playlist/abc
        """
        let lines = TracklistParser.lines(in: text)
        XCTAssertEqual(lines, [
            .init(offset: 0, left: "kryptogram", right: "How Long Have You Been Away? (Extended Mix)"),
            .init(offset: 265, left: "Monkey Safari & DJ Island", right: "Sometimes"),
            .init(offset: 3822, left: "Audiojack", right: "Play With My Mind (Original Mix)")
        ])
    }

    func testVariantsOfLines() {
        let text = """
        [00:00] Artist One – Track One
        (03:10) Artist Two — Track Two (Someone Remix)
        06:20 | Artist Three - Track Three
        Artist Four - Track Four 09:30
        """
        let lines = TracklistParser.lines(in: text)
        XCTAssertEqual(lines.map(\.left), ["Artist One", "Artist Two", "Artist Three", "Artist Four"])
        XCTAssertEqual(lines.map(\.right), ["Track One", "Track Two (Someone Remix)", "Track Three", "Track Four"])
        XCTAssertEqual(lines.map(\.offset), [0, 190, 380, 570])
    }

    func testNumberedLinesWithLabels() {
        let text = """
        Tracklist:
        1. Boards Of Canada – Age Of Capricorn [Warp]
        2. Widowspeak – Angel Number [Captured Tracks]
        3) Der Assistent - Mann Am Telefon
        """
        let candidates = TracklistParser.candidates(in: text)
        XCTAssertEqual(candidates.count, 3)
        // The label in square brackets is not part of the title
        XCTAssertEqual(candidates[0].readings.first, TrackRef(artists: ["Boards Of Canada"], title: "Age Of Capricorn"))
        XCTAssertNil(candidates[0].offset)
    }

    func testUnknownTracksAreSkipped() {
        let text = """
        00:00 Known - Track
        03:00 ID - ID
        06:00 Some Artist - ID
        09:00 Other - Song
        """
        XCTAssertEqual(TracklistParser.lines(in: text).map(\.left), ["Known", "Other"])
    }

    func testTracksPlayedTogether() {
        let lines = TracklistParser.lines(in: """
        00:00 A - One w/ B - Two
        05:00 C - Three
        """)
        XCTAssertEqual(lines, [
            .init(offset: 0, left: "A", right: "One"),
            .init(offset: 0, left: "B", right: "Two"),
            .init(offset: 300, left: "C", right: "Three")
        ])
    }

    func testRemixStaysWithTheTrack() {
        let candidates = TracklistParser.candidates(in: """
        00:00 Kapote, Sam Ruffillo - La La Tune (A-Trak Remix)
        03:00 Jonas Blue, Malive, Jazz-N-Groove - Edge of Desire (Jazz-N-Groove Extended Club Mix)
        """)
        XCTAssertEqual(candidates[0].readings, [TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")])
        XCTAssertEqual(candidates[1].readings.first?.version, "Jazz-N-Groove Extended Club Mix")
    }

    func testOrderFromKnownSongs() {
        let lines = [TracklistParser.Line(offset: 0, left: "True", right: "Lofi Cassette"),
                     TracklistParser.Line(offset: 205, left: "Higher", right: "Haus Geek")]
        XCTAssertEqual(TracklistParser.order(of: lines, known: [(artist: "lofi cassette", title: "true")]), .titleFirst)
        XCTAssertNil(TracklistParser.order(of: lines))
        // Without a known order, both readings, artist first first
        XCTAssertEqual(TracklistParser.readings(of: lines[1], order: nil), [
            TrackRef(artists: ["Higher"], title: "Haus Geek"),
            TrackRef(artists: ["Haus Geek"], title: "Higher")
        ])
    }
}
