import XCTest
@testable import StreamletFeeds

/// Answers InnerTube requests with fixtures and records the requests.
private final class FixtureInnerTube: InnerTubeClient {
    var requests: [(endpoint: String, body: String)] = []

    func post(_ endpoint: String, body: String) async throws -> Data {
        requests.append((endpoint, body))
        if endpoint == "browse" { return try Fixture.data("youtube-music-album.json") }
        if body.contains(YouTubeMusicAdapter.albumsFilter) { return try Fixture.data("youtube-music-search-albums.json") }
        return try Fixture.data("youtube-music-search-songs.json")
    }
}

final class YouTubeMusicAdapterTests: XCTestCase {
    func testSongRows() throws {
        let hits = YouTubeMusicAdapter.tracks(from: try Fixture.data("youtube-music-search-songs.json"))
        XCTAssertEqual(hits.count, 20)
        XCTAssertEqual(hits.first?.title, "La La Tune (A-Trak Remix)")
        XCTAssertEqual(hits.first?.artists, ["Sam Ruffillo", "Kapote", "A-Trak"])
        XCTAssertEqual(hits.first?.url.absoluteString, "https://music.youtube.com/watch?v=JfCmANm4V4E")
    }

    func testResolvesTrack() async throws {
        let client = FixtureInnerTube()
        let resolver = Resolver(adapter: YouTubeMusicAdapter(client: client))
        let hit = try await resolver.resolveTrack([TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")])
        XCTAssertEqual(hit.flatMap { YouTubeMusicAdapter.videoID($0.url) }, "JfCmANm4V4E")
        XCTAssertTrue(client.requests.first?.body.contains("Kapote La La Tune a trak remix") == true)
    }

    func testResolvesAlbumInTrackOrder() async throws {
        let resolver = Resolver(adapter: YouTubeMusicAdapter(client: FixtureInnerTube()))
        let result = try await resolver.resolveAlbum(AlbumRef(artists: ["Lael Neale"], title: "As Killers Do"))
        XCTAssertEqual(result?.album.id, "MPREb_PSnnincXteF")
        XCTAssertEqual(result?.album.artists, ["Lael Neale"])
        XCTAssertEqual(result?.tracks.count, 10)
        XCTAssertEqual(result?.tracks.prefix(3).map(\.title), ["I Wanna Be Unwound", "As Killers Do", "We Can Go Far Out"])
        // Album pages name no artist per track: the album artist counts
        XCTAssertEqual(result?.tracks.first?.artists, ["Lael Neale"])
    }

    func testVideoID() {
        XCTAssertEqual(YouTubeMusicAdapter.videoID(URL(string: "https://music.youtube.com/watch?v=JfCmANm4V4E&list=x")!), "JfCmANm4V4E")
        XCTAssertNil(YouTubeMusicAdapter.videoID(URL(string: "https://www.youtube.com/watch?v=JfCmANm4V4E")!))
        XCTAssertNil(YouTubeMusicAdapter.videoID(URL(string: "https://music.youtube.com/watch?v=bad")!))
    }
}
