import XCTest
@testable import StreamletFeeds

final class ConcertTests: XCTestCase {
    private let json = """
    [
      {"id": 1, "name": "Agnes Obel", "sorting_name": "Agnes Obel",
       "name_linked": "<a href=\\"/artists/agnes-obel/\\" class=\\"artist_page\\">Agnes Obel</a>",
       "canceled": "", "date": "2027-11-12", "date_to": "",
       "venue": {"city": "Hamburg", "name": "Laeiszhalle", "country": "D"}},
      {"id": 2, "name": "Agnes Obel", "sorting_name": "Agnes Obel", "name_linked": "Agnes Obel",
       "canceled": "", "date": "2027-09-21", "date_to": "",
       "venue": {"city": "Düsseldorf", "name": "Tonhalle", "country": "D"}},
      {"id": 3, "name": "Acid Fest 2027 (mit Islandman, Abarra, Howtokope. u. a.)", "sorting_name": "", "name_linked": "",
       "canceled": "", "date": "2027-04-10", "date_to": "2027-04-11",
       "venue": {"city": "Hamburg", "name": "Knust", "country": "D"}},
      {"id": 4, "name": "Charlotte Adigéry & Bolis Pupul", "sorting_name": "", "name_linked": "",
       "canceled": "abgesagt", "date": "2027-03-09", "date_to": "",
       "venue": {"city": "Hamburg", "name": "Mojo Club", "country": "D"}},
      {"id": 5, "name": "Charlotte Adigéry & Bolis Pupul", "sorting_name": "", "name_linked": "",
       "canceled": "", "date": "2027-03-10", "date_to": "",
       "venue": {"city": "Hamburg", "name": "Uebel & Gefährlich", "country": "D"}},
      {"id": 6, "name": "Broken", "sorting_name": "", "name_linked": "", "canceled": "", "date": "not a date",
       "date_to": "", "venue": {"city": "Hamburg", "name": "X", "country": "D"}}
    ]
    """

    private func concerts() throws -> [Concert] {
        try ByteFMConcerts.parse(Data(json.utf8))
    }

    func testParse() throws {
        let list = try concerts()
        XCTAssertEqual(list.count, 5)
        let obel = list[0]
        XCTAssertEqual(obel.id, "bytefm-1")
        XCTAssertEqual(obel.city, "Hamburg")
        XCTAssertEqual(obel.venue, "Laeiszhalle")
        XCTAssertNil(obel.lastDay)
        XCTAssertFalse(obel.isCanceled)
        XCTAssertEqual(obel.link, URL(string: "https://www.byte.fm/artists/agnes-obel/"))
        XCTAssertEqual(list[2].lastDay, "2027-04-11")
        XCTAssertTrue(list[3].isCanceled)
    }

    func testArtistKeys() throws {
        let fest = try concerts()[2]
        XCTAssertTrue(fest.artistKeys.isSuperset(of: ["islandman", "abarra", "howtokope", "acid fest 2027"]))
        let duo = try concerts()[4]
        XCTAssertTrue(duo.artistKeys.isSuperset(of: ["charlotte adigery and bolis pupul", "charlotte adigery", "bolis pupul"]))
    }

    func testIndexFindsConcertsInTheCity() throws {
        let index = ConcertIndex(concerts: try concerts(), city: "hamburg")
        let today = "2026-12-05"
        XCTAssertEqual(index.concerts(forArtist: "Agnes Obel", today: today).map(\.id), ["bytefm-1"])
        // The artist of a track can name more than one artist.
        XCTAssertEqual(index.concerts(forArtist: "Abarra feat. Someone", today: today).map(\.id), ["bytefm-3"])
        // The canceled concert is not there, the other concert of the duo is.
        XCTAssertEqual(index.concerts(forArtist: "Charlotte Adigéry, Bolis Pupul", today: today).map(\.id), ["bytefm-5"])
        XCTAssertEqual(index.concerts(forArtist: "Bolis Pupul", today: today).map(\.id), ["bytefm-5"])
        XCTAssertTrue(index.concerts(forArtist: "Someone Else", today: today).isEmpty)
    }

    func testPastConcertsAreNotFound() throws {
        let index = ConcertIndex(concerts: try concerts(), city: "Hamburg")
        XCTAssertTrue(index.concerts(forArtist: "Agnes Obel", today: "2027-11-13").isEmpty)
        // A festival counts until its last day.
        XCTAssertEqual(index.concerts(forArtist: "Islandman", today: "2027-04-11").map(\.id), ["bytefm-3"])
    }

    func testNoCityNoConcerts() throws {
        XCTAssertTrue(ConcertIndex(concerts: try concerts(), city: nil).concerts(forArtist: "Agnes Obel", today: "2026-01-01").isEmpty)
    }
}
