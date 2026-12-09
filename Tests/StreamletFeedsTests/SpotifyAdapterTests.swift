import XCTest
@testable import StreamletFeeds

/// Answers Spotify queries with fixtures and records the queries.
private final class FixtureGraphQL: GraphQLClient {
    var queries: [(name: String, variables: String)] = []
    let answers: [String: String]

    init(_ answers: [String: String]) { self.answers = answers }

    func query(_ operation: SpotifyAdapter.Operation, variables: String) async throws -> Data {
        queries.append((operation.name, variables))
        guard let name = answers[operation.name] else { return Data("{}".utf8) }
        return try Fixture.data(name)
    }
}

final class SpotifyAdapterTests: XCTestCase {
    private let fixtures = ["searchTracks": "spotify-search-tracks.json",
                            "searchAlbums": "spotify-search-albums.json",
                            "queryAlbumTracks": "spotify-album-tracks.json"]

    func testResolvesTrack() async throws {
        let client = FixtureGraphQL(fixtures)
        let resolver = Resolver(adapter: SpotifyAdapter(client: client))
        let hit = try await resolver.resolveTrack([TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")])
        // Spotify writes the version after a dash
        XCTAssertEqual(hit?.title, "La La Tune - A-Trak Remix")
        XCTAssertEqual(hit?.url.host, "open.spotify.com")
        // The 300 pixel cover: the smallest one that is large enough
        XCTAssertEqual(hit?.artwork?.host, "i.scdn.co")
        XCTAssertEqual(hit.flatMap { SpotifyAdapter.trackURI($0.url) }?.hasPrefix("spotify:track:"), true)
        let variables = try XCTUnwrap(client.queries.first?.variables)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(variables.utf8)) as? [String: Any])
        XCTAssertEqual(object["searchTerm"] as? String, "Kapote La La Tune a trak remix")
    }

    func testResolvesAlbumWithTracks() async throws {
        let client = FixtureGraphQL(fixtures)
        let resolver = Resolver(adapter: SpotifyAdapter(client: client))
        let result = try await resolver.resolveAlbum(AlbumRef(artists: ["Lael Neale"], title: "As Killers Do"))
        XCTAssertEqual(result?.album.id, "0QYXOxreBxzZZ6XduyDCtZ")
        XCTAssertEqual(result?.album.artwork?.host, "i.scdn.co")
        XCTAssertEqual(result?.tracks.count, 10)
        XCTAssertEqual(result?.tracks.first?.title, "I Wanna Be Unwound")
        XCTAssertEqual(result?.tracks.first?.plays, 18298)
        XCTAssertEqual(AlbumSelection.twoMostPlayed.tracks(of: result?.tracks ?? []).map(\.plays), [49701, 64812])
        XCTAssertTrue(client.queries.last?.variables.contains("spotify:album:0QYXOxreBxzZZ6XduyDCtZ") == true)
    }

    func testIDs() {
        XCTAssertEqual(SpotifyAdapter.id("spotify:track:5jLRVN3CGBn0Xs4vXbyMW9", kind: "track"), "5jLRVN3CGBn0Xs4vXbyMW9")
        XCTAssertNil(SpotifyAdapter.id("spotify:album:5jLRVN3CGBn0Xs4vXbyMW9", kind: "track"))
        XCTAssertNil(SpotifyAdapter.id("spotify:track:short", kind: "track"))
        XCTAssertEqual(SpotifyAdapter.trackURI(URL(string: "https://open.spotify.com/intl-de/track/5jLRVN3CGBn0Xs4vXbyMW9?si=x")!),
                       "spotify:track:5jLRVN3CGBn0Xs4vXbyMW9")
        XCTAssertNil(SpotifyAdapter.trackURI(URL(string: "https://example.com/track/5jLRVN3CGBn0Xs4vXbyMW9")!))
    }

    func testBrokenAnswer() {
        XCTAssertEqual(SpotifyAdapter.tracks(from: Data(#"{"errors":[{"message":"PersistedQueryNotFound"}]}"#.utf8)), [])
    }
}

final class SpotifyArtistTracksTests: XCTestCase {
    private func hit(_ artist: String, _ title: String, _ id: String) -> SearchHit {
        SearchHit(artists: [artist], title: title, url: URL(string: "https://open.spotify.com/track/\(id)")!)
    }

    func testOnlyTheArtistAndEachTitleOnce() {
        let hits = [hit("Marla Venn", "Low Tide Radio", "4nZs3gQ3Dg7M8B0EiYacjA"),
                    hit("Marla Venn Tribute Band", "Harbour Lights", "4Cq5QYNZvvDXFjgoIP3WSB"),
                    hit("Marla Venn", "Low Tide Radio - Live", "4mj3S7W301jKpURJB5iveC"),
                    hit("Marla Venn", "Harbour Lights", "4mj3S7W301jKpURJB5iveD"),
                    hit("Marla Venn", "Pier Nine", "4mj3S7W301jKpURJB5iveE")]
        XCTAssertEqual(SpotifyAdapter.tracks(of: "Marla Venn", in: hits, count: 2),
                       ["spotify:track:4nZs3gQ3Dg7M8B0EiYacjA", "spotify:track:4mj3S7W301jKpURJB5iveD"])
    }
}
