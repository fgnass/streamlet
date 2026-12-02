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
