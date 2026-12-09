import XCTest
@testable import StreamletFeeds

final class SpotifyLibraryTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 0)

    func testLikedSongs() throws {
        let page = try SpotifyLibrary.songs(from: Fixture.data("spotify-liked-songs.json"))
        XCTAssertEqual(page.total, 1203)
        XCTAssertEqual(page.items.map(\.uri), ["spotify:track:4nZs3gQ3Dg7M8B0EiYacjA", "spotify:track:4Cq5QYNZvvDXFjgoIP3WSB",
                                               "spotify:track:4mj3S7W301jKpURJB5iveC"])
        // The artists of the album ("Various Artists") do not count.
        XCTAssertEqual(page.items.map(\.artists), [["Marla Venn", "Odile Fenn"], ["Marla Venn"], ["The Yellow Doors"]])
    }

    func testFollowedArtists() throws {
        let page = try SpotifyLibrary.artists(from: Fixture.data("spotify-followed-artists.json"))
        XCTAssertEqual(page.items, ["The Yellow Doors", "Glasshaus Choir"])
        XCTAssertEqual(page.total, 2)
    }

    func testAnErrorAnswer() {
        let data = Data(#"{"data":null,"errors":[{"message":"Internal Error"}]}"#.utf8)
        XCTAssertThrowsError(try SpotifyLibrary.songs(from: data)) { error in
            XCTAssertEqual((error as? SpotifyLibrary.AnswerError)?.message, "Internal Error")
        }
    }

    func testTaste() throws {
        let songs = try SpotifyLibrary.songs(from: Fixture.data("spotify-liked-songs.json")).items
        let taste = SpotifyLibrary.taste(songs: songs, followed: ["The Yellow Doors", "Glasshaus Choir"], loadedAt: date)
        let byKey = taste.byKey
        XCTAssertEqual(byKey[Normalizer.key("Marla Venn")], .init(name: "Marla Venn", songs: 2))
        XCTAssertEqual(byKey[Normalizer.key("Odile Fenn")], .init(name: "Odile Fenn", songs: 1))
        XCTAssertEqual(byKey[Normalizer.key("The Yellow Doors")], .init(name: "The Yellow Doors", songs: 1, isFavorite: true))
        XCTAssertEqual(byKey[Normalizer.key("Glasshaus Choir")], .init(name: "Glasshaus Choir", songs: 0, isFavorite: true))
        XCTAssertNil(byKey[Normalizer.key("Various Artists")])
    }
}

final class SpotifyLibraryPagingTests: XCTestCase {
    func testStopsAtTheTotal() async throws {
        var offsets: [Int] = []
        let items = try await SpotifyLibrary.all { offset -> SpotifyLibrary.Page<Int> in
            offsets.append(offset)
            // Spotify gives fewer items than asked: the total tells when the list ends.
            return .init(items: Array(offset..<min(offset + 100, 250)), total: 250)
        }
        XCTAssertEqual(items.count, 250)
        XCTAssertEqual(offsets, [0, 100, 200])
    }

    func testStopsAtAPageThatIsNotFullWithoutTotal() async throws {
        var calls = 0
        let items = try await SpotifyLibrary.all { offset -> SpotifyLibrary.Page<Int> in
            calls += 1
            return .init(items: Array(offset..<min(offset + SpotifyLibrary.pageSize, 700)), total: nil)
        }
        XCTAssertEqual(items.count, 700)
        XCTAssertEqual(calls, 2)
    }
}
