import XCTest
@testable import StreamletFeeds

/// Answers Deezer API requests with fixtures and records the requested URLs.
private final class FixtureClient: HTTPClient {
    var requests: [URL] = []
    let answers: [String: String]

    init(_ answers: [String: String]) { self.answers = answers }

    func data(from url: URL) async throws -> Data {
        requests.append(url)
        guard let name = answers.first(where: { url.path == $0.key })?.value else { return Data(#"{"data":[]}"#.utf8) }
        return try Fixture.data(name)
    }
}

final class ResolverTests: XCTestCase {
    func testResolvesTrackWithDeezer() async throws {
        let client = FixtureClient(["/search": "deezer-search-track.json"])
        let resolver = Resolver(adapter: DeezerAdapter(client: client))
        let ref = TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")
        let hit = try await resolver.resolveTrack([ref])
        XCTAssertEqual(hit?.title, "La La Tune (A-Trak Remix)")
        XCTAssertEqual(hit?.url.absoluteString.hasPrefix("https://www.deezer.com/track/"), true)
        XCTAssertEqual(hit?.artwork?.host, "cdn-images.dzcdn.net")
        // The remix name is part of the query, "Remix" alone is not soft
        let query = URLComponents(url: try XCTUnwrap(client.requests.first), resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "q" }?.value
        XCTAssertEqual(query, "Kapote La La Tune a trak remix")
    }

    func testTriesTheSecondReading() async throws {
        // Only the reading with the artist "Sam Ruffillo" matches the fixture
        let client = FixtureClient(["/search": "deezer-search-track.json"])
        let resolver = Resolver(adapter: DeezerAdapter(client: client))
        let readings = [TrackRef(artists: ["La La Tune"], title: "Sam Ruffillo", version: "A-Trak Remix"),
                        TrackRef(artists: ["Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")]
        let hit = try await resolver.resolveTrack(readings)
        XCTAssertEqual(hit?.artists, ["Sam Ruffillo"])
    }

    func testNotFound() async throws {
        let resolver = Resolver(adapter: DeezerAdapter(client: FixtureClient([:])))
        let hit = try await resolver.resolveTrack([TrackRef(artists: ["Nobody"], title: "Nothing")])
        XCTAssertNil(hit)
    }

    func testResolvesAlbumWithTracks() async throws {
        let client = FixtureClient(["/search/album": "deezer-search-album.json",
                                    "/album/1036867692/tracks": "deezer-album-tracks.json"])
        let resolver = Resolver(adapter: DeezerAdapter(client: client))
        let result = try await resolver.resolveAlbum(AlbumRef(artists: ["Lael Neale"], title: "As Killers Do"))
        XCTAssertEqual(result?.album.title, "As Killers Do")
        XCTAssertEqual(result?.tracks.count, 10)
        XCTAssertEqual(result?.tracks.first?.title, "I Wanna Be Unwound")
        // Deezer ranks the tracks by popularity
        XCTAssertEqual(result?.tracks.first?.plays, 421833)
        XCTAssertEqual(AlbumSelection.mostPlayed.tracks(of: result?.tracks ?? []).map(\.title), ["As Killers Do"])
    }

    func testAlbumSelection() {
        func hit(_ title: String, _ plays: Int?) -> SearchHit {
            SearchHit(artists: ["A"], title: title, url: URL(string: "https://www.deezer.com/track/1")!, plays: plays)
        }
        let tracks = [hit("One", 10), hit("Two", 50), hit("Three", 5), hit("Four", 30)]
        XCTAssertEqual(AlbumSelection.all.tracks(of: tracks), tracks)
        XCTAssertEqual(AlbumSelection.mostPlayed.tracks(of: tracks).map(\.title), ["Two"])
        // Album order stays
        XCTAssertEqual(AlbumSelection.twoMostPlayed.tracks(of: tracks).map(\.title), ["Two", "Four"])
        // Without play counts, the first tracks count
        let unknown = [hit("One", nil), hit("Two", nil), hit("Three", nil)]
        XCTAssertEqual(AlbumSelection.twoMostPlayed.tracks(of: unknown).map(\.title), ["One", "Two"])
        XCTAssertEqual(AlbumSelection.twoMostPlayed.tracks(of: [hit("One", 1)]).map(\.title), ["One"])
        XCTAssertEqual(AlbumSelection.mostPlayed.tracks(of: []), [])
    }

    func testCacheUpgrade() throws {
        let hit = SearchHit(artists: ["Foo"], title: "Bar", url: URL(string: "https://www.deezer.com/track/1")!)
        let album = AlbumHit(artists: ["Foo"], title: "Baz", url: URL(string: "https://www.deezer.com/album/2")!, id: "2")
        let track = QueueItem.track([TrackRef(artists: ["Foo"], title: "Bar")])
        let albumItem = QueueItem.album(AlbumRef(artists: ["Foo"], title: "Baz"))
        var cache = ResolverCache()
        cache.store(.track(hit), for: track, service: .deezer)
        cache.store(.album(album, tracks: [hit]), for: albumItem, service: .deezer)
        let missing = QueueItem.track([TrackRef(artists: ["Nobody"], title: "Nothing")])
        cache.store(.notFound, for: missing, service: .deezer)
        XCTAssertFalse(cache.upgrade())
        // A cache from before version 2 has no "version". Results without play counts and
        // covers are searched again; "not found" stays.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cache)) as! [String: Any]
        json["version"] = nil
        var old = try JSONDecoder().decode(ResolverCache.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.upgrade())
        XCTAssertNil(old.result(for: track, service: .deezer))
        XCTAssertNil(old.result(for: albumItem, service: .deezer))
        XCTAssertEqual(old.result(for: missing, service: .deezer), .notFound)
        XCTAssertFalse(old.upgrade())
    }

    func testArtworkHosts() {
        XCTAssertNotNil(Artwork.url("https://lh3.googleusercontent.com/abc=w120-h120"))
        XCTAssertNil(Artwork.url("http://i.scdn.co/image/abc"))
        XCTAssertNil(Artwork.url("https://example.com/cover.jpg"))
        XCTAssertNil(Artwork.url("https://scdn.co.example.com/cover.jpg"))
        XCTAssertEqual(Artwork.best([("https://i.scdn.co/640", 640), ("https://i.scdn.co/64", 64), ("https://i.scdn.co/300", 300)])?.path, "/300")
        XCTAssertEqual(Artwork.best([("https://i.scdn.co/64", 64), ("https://i.scdn.co/60", 60)])?.path, "/64")
    }

    func testCache() {
        var cache = ResolverCache()
        let item = QueueItem.track([TrackRef(artists: ["The Foo"], title: "Bär")])
        let same = QueueItem.track([TrackRef(artists: ["foo"], title: "Bar")])
        let hit = SearchHit(artists: ["Foo"], title: "Bar", url: URL(string: "https://www.deezer.com/track/1")!)
        let now = Date()
        cache.store(.track(hit), for: item, service: .deezer, now: now)
        XCTAssertEqual(cache.result(for: same, service: .deezer, now: now), .track(hit))
        XCTAssertNil(cache.result(for: same, service: .youtubeMusic, now: now))

        // "Not found" expires, so the service is asked again later
        let other = QueueItem.track([TrackRef(artists: ["Nobody"], title: "Nothing")])
        cache.store(.notFound, for: other, service: .deezer, now: now)
        XCTAssertEqual(cache.result(for: other, service: .deezer, now: now.addingTimeInterval(3600)), .notFound)
        XCTAssertNil(cache.result(for: other, service: .deezer, now: now.addingTimeInterval(ResolverCache.notFoundLifetime + 1)))
    }

    func testCacheRoundTrip() throws {
        var cache = ResolverCache()
        cache.store(.notFound, for: .album(AlbumRef(artists: ["A"], title: "B")), service: .deezer)
        let decoded = try JSONDecoder().decode(ResolverCache.self, from: JSONEncoder().encode(cache))
        XCTAssertEqual(decoded, cache)
    }
}
