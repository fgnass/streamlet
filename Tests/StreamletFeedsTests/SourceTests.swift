import XCTest
@testable import StreamletFeeds

final class SourceTests: XCTestCase {
    private func track(_ title: String) -> Candidate {
        Candidate(item: .track([TrackRef(artists: ["A"], title: title)]))
    }

    func testNewItems() {
        var source = Source(url: URL(string: "https://www.byte.fm/blog/tracks-des-tages/")!)
        let date = Date()
        source.update(items: [track("One"), track("Two"), track("One")], title: "Tracks des Tages", at: date)
        // The first reading is new: the user has not seen it
        XCTAssertEqual(source.newItems.map(\.item), [track("One").item, track("Two").item])
        XCTAssertEqual(source.title, "Tracks des Tages")
        XCTAssertEqual(source.loadedAt, date)

        source.markSeen(source.items.map(\.item) + [track("Elsewhere").item])
        XCTAssertTrue(source.newItems.isEmpty)
        XCTAssertFalse(source.seen.contains(track("Elsewhere").item))

        // The next day a new track comes first, and "Two" drops off the page
        source.update(items: [track("Three"), track("One")], title: nil, at: date)
        XCTAssertEqual(source.newItems.map(\.item), [track("Three").item])
        XCTAssertTrue(source.isNew(track("Three").item))
        XCTAssertFalse(source.isNew(track("One").item))
        XCTAssertEqual(source.seen, [track("One").item])
        XCTAssertEqual(source.title, "Tracks des Tages")
    }

    func testTitles() {
        func short(_ title: String, _ url: String) -> String? { Source.shortTitle(title, url: URL(string: url)!) }
        XCTAssertEqual(short("Die Tracks des Tages – täglich ein toller Song aus der ByteFM Redaktion", "https://www.byte.fm/blog/"),
                       "Die Tracks des Tages")
        XCTAssertEqual(short("Die 50 besten Alben des Jahres 2026 – HHV Mag", "https://www.hhv-mag.com/feature/"),
                       "Die 50 besten Alben des Jahres 2026")
        XCTAssertEqual(short("Discover Weekly - Spotify | Spotify", "https://open.spotify.com/playlist/1"), "Discover Weekly")
        XCTAssertEqual(short("2026 – Woche 26 – ByteFM Charts vom 30.06.2026 – ByteFM", "https://www.byte.fm/sendungen/"),
                       "2026 – Woche 26")
        XCTAssertEqual(short("Lo-Fi House Mix | VIENE - YouTube", "https://www.youtube.com/watch?v=1"), "Lo-Fi House Mix – VIENE")
        XCTAssertEqual(short("Say It With Garage Flowers – Musical musings from the dark corner of a pub", "https://sayitwithgarageflowers.com/"),
                       "Say It With Garage Flowers")
        XCTAssertEqual(short("Jede Woche die beste Musik im Album der Woche bei ByteFM", "https://www.byte.fm/blog/"),
                       "Jede Woche die beste Musik im Album der Woche bei ByteFM")
        XCTAssertNil(Source.shortTitle("  "))
        // A title from a suggestion stays
        var source = Source(url: URL(string: "https://www.kexp.org/")!, title: "KEXP Song of the Day")
        source.update(items: [], title: "Song of the Day | KEXP", at: Date())
        XCTAssertEqual(source.title, "KEXP Song of the Day")
    }

    func testCodable() throws {
        var source = Source(url: URL(string: "https://example.com/")!, title: "Example")
        source.update(items: [Candidate(item: .album(AlbumRef(artists: ["B"], title: "LP")), offset: 12)], title: nil, at: Date(timeIntervalSince1970: 0))
        let copy = try JSONDecoder().decode(Source.self, from: JSONEncoder().encode(source))
        XCTAssertEqual(copy, source)
    }

    func testSamePage() {
        XCTAssertTrue(Source.samePage(URL(string: "https://www.byte.fm/blog/tracks-des-tages/")!,
                                      URL(string: "http://byte.fm/blog/tracks-des-tages")!))
        XCTAssertFalse(Source.samePage(URL(string: "https://byte.fm/blog/a/")!, URL(string: "https://byte.fm/blog/b/")!))
    }
}
