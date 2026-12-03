import Foundation

/// Searches one service. An adapter only returns what the service finds: `Resolver`
/// decides which result is the right one.
public protocol SearchAdapter {
    var service: ServiceID { get }
    func searchTracks(_ query: String) async throws -> [SearchHit]
    func searchAlbums(_ query: String) async throws -> [AlbumHit]
    func albumTracks(_ album: AlbumHit) async throws -> [SearchHit]
}

/// Finds the link of a queue item in one service.
public struct Resolver {
    public let adapter: SearchAdapter

    public init(adapter: SearchAdapter) {
        self.adapter = adapter
    }

    /// The first reading that the service has, or nil.
    public func resolveTrack(_ readings: [TrackRef]) async throws -> SearchHit? {
        for ref in readings {
            for query in Self.queries(for: ref) {
                let hits = try await adapter.searchTracks(query)
                if let hit = Matcher.best(for: ref, in: hits) { return hit }
            }
        }
        return nil
    }

    /// The album and its tracks, or nil.
    public func resolveAlbum(_ album: AlbumRef) async throws -> (album: AlbumHit, tracks: [SearchHit])? {
        let query = ([album.artists.first ?? "", album.title]).joined(separator: " ")
        let hits = try await adapter.searchAlbums(query)
        guard let hit = hits.first(where: { Matcher.matches(album, $0) }) else { return nil }
        let tracks = try await adapter.albumTracks(hit)
        return tracks.isEmpty ? nil : (hit, tracks)
    }

    /// Search texts for a track, the most precise first. A version that changes the
    /// song ("A-Trak Remix") is part of the query, a soft one ("Extended Mix") is not.
    static func queries(for ref: TrackRef) -> [String] {
        let version = ref.version.map { v in
            Normalizer.tokens(v).filter { !Normalizer.softVersionWords.contains($0) }.joined(separator: " ")
        } ?? ""
        guard let artist = ref.artists.first else {
            return [[ref.title, version].filter { !$0.isEmpty }.joined(separator: " ")]
        }
        let full = [artist, ref.title, version].filter { !$0.isEmpty }.joined(separator: " ")
        let short = [artist, ref.title].joined(separator: " ")
        return full == short ? [full] : [full, short]
    }
}

/// Loads data from the network. Tests give an implementation that reads fixtures.
public protocol HTTPClient {
    func data(from url: URL) async throws -> Data
}

public struct URLSessionClient: HTTPClient {
    public init() {}

    public func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// The public Deezer API. It needs no key. The advanced search
/// (`artist:"…" track:"…"`) misses tracks that the plain search finds, so only the
/// plain search is used.
public struct DeezerAdapter: SearchAdapter {
    public let service = ServiceID.deezer
    let client: HTTPClient

    public init(client: HTTPClient = URLSessionClient()) {
        self.client = client
    }

    private struct TrackList: Decodable {
        struct Track: Decodable {
            struct Artist: Decodable { let name: String }
            let title: String
            let link: String
            struct Album: Decodable { let cover_medium: String? }
            let artist: Artist
            let rank: Int?
            /// Not in the tracks of an album
            let album: Album?
        }
        let data: [Track]
    }

    private struct AlbumList: Decodable {
        struct Album: Decodable {
            struct Artist: Decodable { let name: String }
            let id: Int
            let title: String
            let link: String
            let artist: Artist
            let cover_medium: String?
        }
        let data: [Album]
    }

    static func url(_ path: String, query: String? = nil, limit: Int) -> URL {
        var components = URLComponents(string: "https://api.deezer.com")!
        components.path = path
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if let query { items.insert(URLQueryItem(name: "q", value: query), at: 0) }
        components.queryItems = items
        return components.url!
    }

    public func searchTracks(_ query: String) async throws -> [SearchHit] {
        let data = try await client.data(from: Self.url("/search", query: query, limit: 15))
        return Self.tracks(from: data)
    }

    public func searchAlbums(_ query: String) async throws -> [AlbumHit] {
        let data = try await client.data(from: Self.url("/search/album", query: query, limit: 10))
        return Self.albums(from: data)
    }

    public func albumTracks(_ album: AlbumHit) async throws -> [SearchHit] {
        let data = try await client.data(from: Self.url("/album/\(album.id)/tracks", limit: 200))
        return Self.tracks(from: data)
    }

    /// Only links to deezer.com: the data comes from the network.
    static func tracks(from data: Data) -> [SearchHit] {
        guard let list = try? JSONDecoder().decode(TrackList.self, from: data) else { return [] }
        return list.data.compactMap { track in
            guard let url = deezerURL(track.link) else { return nil }
            return SearchHit(artists: [track.artist.name], title: track.title, url: url, plays: track.rank,
                             artwork: Artwork.url(track.album?.cover_medium))
        }
    }

    static func albums(from data: Data) -> [AlbumHit] {
        guard let list = try? JSONDecoder().decode(AlbumList.self, from: data) else { return [] }
        return list.data.compactMap { album in
            guard let url = deezerURL(album.link) else { return nil }
            return AlbumHit(artists: [album.artist.name], title: album.title, url: url, id: String(album.id),
                            artwork: Artwork.url(album.cover_medium))
        }
    }

    /// The id in a track link: "https://www.deezer.com/track/123" or ".../de/track/123" gives "123".
    public static func trackID(_ url: URL) -> String? {
        guard let host = url.host, ServiceID.forHost(host) == .deezer else { return nil }
        let parts = url.pathComponents
        guard let index = parts.lastIndex(of: "track"), index + 1 < parts.count else { return nil }
        let id = parts[index + 1]
        return !id.isEmpty && id.count <= 20 && id.allSatisfy(\.isASCII) && id.allSatisfy(\.isNumber) ? id : nil
    }

    private static func deezerURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https",
              let host = url.host, ServiceID.forHost(host) == .deezer
        else { return nil }
        return url
    }
}
