import Foundation

/// Runs a query of Spotify's web player. Spotify's public Web API refuses the token of
/// the web player, so the app runs the player's own GraphQL queries in the open page.
public protocol GraphQLClient {
    /// `variables` is a JSON object. Returns the JSON answer.
    func query(_ operation: SpotifyAdapter.Operation, variables: String) async throws -> Data
}

/// Searches Spotify with the queries of its web player.
public struct SpotifyAdapter: SearchAdapter {
    public let service = ServiceID.spotify
    let client: GraphQLClient

    public init(client: GraphQLClient) {
        self.client = client
    }

    /// A persisted query of the web player. The hash changes with new versions of the
    /// player: the page script finds the current one when Spotify refuses this one.
    public struct Operation: Equatable {
        public let name: String
        public let hash: String

        public static let searchTracks = Operation(name: "searchTracks", hash: "b02683192a98dde7966b5e6655a79eeb62713eab703eda9902c932818dd52751")
        public static let searchAlbums = Operation(name: "searchAlbums", hash: "202cb3305e31e5a0767ba7925f28bd728cf8f8b0217e6da43909056071cd70e9")
        public static let queryAlbumTracks = Operation(name: "queryAlbumTracks", hash: "0b6ce3511e1b02e4a40fa95440f992acbe85080eb308af9194322d708fc1914f")
    }

    static func searchVariables(_ query: String, limit: Int) -> String {
        json([
            "searchTerm": query, "offset": 0, "limit": limit, "numberOfTopResults": limit,
            "includeAudiobooks": false, "includePreReleases": false, "includeAlbumPreReleases": false,
            "includeAuthors": false, "includeEpisodeContentRatingsV2": false,
        ])
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    public func searchTracks(_ query: String) async throws -> [SearchHit] {
        Self.tracks(from: try await client.query(.searchTracks, variables: Self.searchVariables(query, limit: 15)))
    }

    public func searchAlbums(_ query: String) async throws -> [AlbumHit] {
        Self.albums(from: try await client.query(.searchAlbums, variables: Self.searchVariables(query, limit: 10)))
    }

    public func albumTracks(_ album: AlbumHit) async throws -> [SearchHit] {
        let variables = Self.json(["uri": "spotify:album:\(album.id)", "offset": 0, "limit": 300])
        return Self.albumTracks(from: try await client.query(.queryAlbumTracks, variables: variables))
    }

    // MARK: Answers

    private struct Artists: Decodable {
        struct Item: Decodable {
            struct Profile: Decodable { let name: String }
            let profile: Profile
        }
        let items: [Item]
        var names: [String] { items.map(\.profile.name) }
    }

    private struct Playability: Decodable { let playable: Bool }

    private struct CoverArt: Decodable {
        struct Source: Decodable {
            let url: String
            let width: Int?
        }
        let sources: [Source]
        var best: URL? { Artwork.best(sources.map { ($0.url, $0.width) }) }
    }

    private struct AlbumOfTrack: Decodable { let coverArt: CoverArt? }

    private struct Track: Decodable {
        let name: String
        let uri: String
        let artists: Artists
        let playability: Playability?
        /// Only in album answers, as text: "18298"
        let playcount: String?
        /// Only in search answers
        let albumOfTrack: AlbumOfTrack?
    }

    private struct TrackSearch: Decodable {
        struct Data: Decodable { let searchV2: Search }
        struct Search: Decodable { let tracksV2: Items }
        struct Items: Decodable { let items: [Item] }
        struct Item: Decodable { let item: Wrapper }
        struct Wrapper: Decodable { let data: Track? }
        let data: Data
    }

    private struct AlbumSearch: Decodable {
        struct Data: Decodable { let searchV2: Search }
        struct Search: Decodable { let albumsV2: Items }
        struct Items: Decodable { let items: [Item] }
        struct Item: Decodable { let data: Album? }
        struct Album: Decodable {
            let name: String
            let uri: String
            let artists: Artists
            let coverArt: CoverArt?
        }
        let data: Data
    }

    private struct AlbumTracks: Decodable {
        struct Data: Decodable { let albumUnion: Album }
        struct Album: Decodable { let tracksV2: Items }
        struct Items: Decodable { let items: [Item] }
        struct Item: Decodable { let track: Track }
        let data: Data
    }

    /// Only playable tracks: Spotify also lists tracks that it cannot play in the country.
    static func tracks(from data: Data) -> [SearchHit] {
        guard let answer = try? JSONDecoder().decode(TrackSearch.self, from: data) else { return [] }
        return answer.data.searchV2.tracksV2.items.compactMap { $0.item.data.flatMap(hit) }
    }

    static func albums(from data: Data) -> [AlbumHit] {
        guard let answer = try? JSONDecoder().decode(AlbumSearch.self, from: data) else { return [] }
        return answer.data.searchV2.albumsV2.items.compactMap { item in
            guard let album = item.data, let id = id(album.uri, kind: "album"),
                  let url = URL(string: "https://open.spotify.com/album/\(id)") else { return nil }
            return AlbumHit(artists: album.artists.names, title: album.name, url: url, id: id, artwork: album.coverArt?.best)
        }
    }

    static func albumTracks(from data: Data) -> [SearchHit] {
        guard let answer = try? JSONDecoder().decode(AlbumTracks.self, from: data) else { return [] }
        return answer.data.albumUnion.tracksV2.items.compactMap { hit($0.track) }
    }

    private static func hit(_ track: Track) -> SearchHit? {
        guard track.playability?.playable != false, let id = id(track.uri, kind: "track"),
              let url = URL(string: "https://open.spotify.com/track/\(id)") else { return nil }
        return SearchHit(artists: track.artists.names, title: track.name, url: url, plays: track.playcount.flatMap { Int($0) },
                         artwork: track.albumOfTrack?.coverArt?.best)
    }

    /// "spotify:track:ID" gives "ID". Spotify ids are 22 letters and digits.
    static func id(_ uri: String, kind: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify", parts[1] == kind else { return nil }
        let id = String(parts[2])
        return id.count == 22 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? id : nil
    }

    /// The URI of a track link: "https://open.spotify.com/track/ID" gives "spotify:track:ID".
    public static func trackURI(_ url: URL) -> String? {
        guard let host = url.host, ServiceID.forHost(host) == .spotify else { return nil }
        let parts = url.pathComponents
        guard let index = parts.lastIndex(of: "track"), index + 1 < parts.count else { return nil }
        let uri = "spotify:track:\(parts[index + 1])"
        return id(uri, kind: "track") == nil ? nil : uri
    }

    /// The URIs of the first `count` tracks of the artist in the hits of a search for its
    /// name. Spotify gives the most played first. A title comes once: a live or radio
    /// version of a song is no other song.
    public static func tracks(of artist: String, in hits: [SearchHit], count: Int) -> [String] {
        let key = Normalizer.key(artist)
        var titles = Set<String>()
        var uris: [String] = []
        for hit in hits where uris.count < count && hit.artists.contains(where: { Normalizer.key($0) == key }) {
            let title = Normalizer.key(hit.title.components(separatedBy: " - ")[0])
            guard titles.insert(title).inserted, let uri = trackURI(hit.url) else { continue }
            uris.append(uri)
        }
        return uris
    }
}
