import XCTest
@testable import StreamletFeeds

final class ConcertMatchTests: XCTestCase {
    private func concert(_ name: String) -> Concert {
        Concert(id: name, name: name, day: "2027-01-01", city: "Hamburg", venue: "Knust")
    }

    private let date = Date(timeIntervalSince1970: 0)

    func testNameGroups() {
        XCTAssertEqual(concert("Agnes Obel").artistNameGroups, [["Agnes Obel"]])
        XCTAssertEqual(concert("Charlotte Adigéry & Bolis Pupul").artistNameGroups,
                       [["Charlotte Adigéry & Bolis Pupul", "Charlotte Adigéry", "Bolis Pupul"]])
        XCTAssertEqual(concert("Acid Fest 2027 (mit Islandman, Kalle & Aldi, Howtokope. u. a.)").artistNameGroups,
                       [["Acid Fest 2027"], ["Islandman"], ["Kalle & Aldi", "Kalle", "Aldi"], ["Howtokope."]])
    }

    func testTitleAndLineup() {
        let fest = concert("Acid Fest 2027 (mit Islandman, Abarra u. a.)")
        XCTAssertEqual(fest.title, "Acid Fest 2027")
        XCTAssertEqual(fest.lineup, "Islandman, Abarra u. a.")
        XCTAssertEqual(concert("Agnes Obel").title, "Agnes Obel")
        XCTAssertNil(concert("Agnes Obel").lineup)
    }

    func testTheWholeNameComesBeforeItsParts() {
        let duo = concert("Charlotte Adigéry & Bolis Pupul")
        let known = ["charlotte adigery and bolis pupul": ArtistInfo(artist: DeezerArtist(id: 1, name: "Charlotte Adigéry & Bolis Pupul"), loadedAt: date),
                     "bolis pupul": ArtistInfo(artist: DeezerArtist(id: 2, name: "Bolis Pupul"), loadedAt: date)]
        XCTAssertEqual(ConcertMatcher.artists(of: duo, infos: known).map(\.name), ["Charlotte Adigéry & Bolis Pupul"])
        let unknownWhole = ["charlotte adigery and bolis pupul": ArtistInfo(artist: nil, loadedAt: date)]
        XCTAssertEqual(ConcertMatcher.artists(of: duo, infos: unknownWhole).map(\.name), ["Charlotte Adigéry", "Bolis Pupul"])
    }

    func testFavoriteByIDAndByName() {
        let taste = Taste(artists: [10: .init(name: "Khruangbin", songs: 8), 11: .init(name: "Sade", songs: 12)], loadedAt: date)
        let byID = ["khruangbin": ArtistInfo(artist: DeezerArtist(id: 10, name: "Khruangbin"), loadedAt: date)]
        XCTAssertEqual(ConcertMatcher.match(concert("Khruangbin"), infos: byID, taste: taste),
                       .favorite(artist: "Khruangbin", songs: 8, isFavorite: false))
        // Without Deezer data the name still counts.
        XCTAssertEqual(ConcertMatcher.match(concert("Sade"), infos: [:], taste: taste),
                       .favorite(artist: "Sade", songs: 12, isFavorite: false))
    }

    func testSimilarSortsTheBestLikedFirst() {
        let taste = Taste(artists: [10: .init(name: "Khruangbin", songs: 8), 11: .init(name: "Sade", songs: 12),
                                    12: .init(name: "Robot Koch", isFavorite: true)], loadedAt: date)
        let infos = ["new band": ArtistInfo(artist: DeezerArtist(id: 99, name: "New Band"),
                                            related: [DeezerArtist(id: 12, name: "Robot Koch"), DeezerArtist(id: 10, name: "Khruangbin"),
                                                      DeezerArtist(id: 11, name: "Sade"), DeezerArtist(id: 50, name: "Other")],
                                            loadedAt: date)]
        // Sade: 12 songs, at most 10. Khruangbin: 8. Robot Koch: a favorite artist without songs, 5.
        XCTAssertEqual(ConcertMatcher.match(concert("New Band"), infos: infos, taste: taste),
                       .similar(to: ["Sade", "Khruangbin", "Robot Koch"], score: 23))
        XCTAssertNil(ConcertMatcher.match(concert("Unknown"), infos: infos, taste: taste))
        // One related artist with one favorite song is too little.
        let weak = Taste(artists: [10: .init(name: "Khruangbin", songs: 1)], loadedAt: date)
        XCTAssertNil(ConcertMatcher.match(concert("New Band"), infos: infos, taste: weak))
    }

    func testSearchTakesOnlyTheExactName() throws {
        let json = """
        {"data": [{"id": 1, "name": "Archive Tapes", "nb_fan": 900},
                  {"id": 2, "name": "Archive", "nb_fan": 300000,
                   "picture_medium": "https://cdn-images.dzcdn.net/images/artist/abc/250x250-000000-80-0-0.jpg"},
                  {"id": 3, "name": "ARCHIVE", "nb_fan": 12}], "total": 3}
        """
        XCTAssertEqual(try DeezerArtistAPI.parseSearch(Data(json.utf8), name: "Archive"),
                       DeezerArtist(id: 2, name: "Archive", picture: URL(string: "https://cdn-images.dzcdn.net/images/artist/abc/250x250-000000-80-0-0.jpg")))
        XCTAssertNil(DeezerArtistAPI.picture("https://cdn-images.dzcdn.net/images/artist//250x250-000000-80-0-0.jpg"))
        XCTAssertNil(try DeezerArtistAPI.parseSearch(Data(json.utf8), name: "Arch"))
        XCTAssertThrowsError(try DeezerArtistAPI.parseSearch(Data(#"{"error": {"type": "Exception", "message": "Quota limit exceeded", "code": 4}}"#.utf8), name: "A"))
    }
}
