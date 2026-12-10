import Foundation

/// An artist in Deezer
public struct DeezerArtist: Codable, Hashable {
    public var id: Int
    public var name: String
    /// A square picture of 250 pixels, when Deezer has one
    public var picture: URL?

    public init(id: Int, name: String, picture: URL? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
    }
}

/// What Deezer knows about a name from a concert listing
public struct ArtistInfo: Codable, Hashable {
    /// The artist with exactly this name, or nil when Deezer has none
    public var artist: DeezerArtist?
    /// The artists that Deezer finds related
    public var related: [DeezerArtist]
    /// The Deezer ids of the most played tracks of the artist, the most played first
    public var topTracks: [Int]?
    /// The genres of the album with the most of these tracks
    public var genres: [String]?
    public var loadedAt: Date
    /// The version of the data. Older data is read again.
    public var version: Int?

    /// 2: with pictures. 3: with top tracks and genres.
    public static let currentVersion = 3

    public init(artist: DeezerArtist?, related: [DeezerArtist] = [], topTracks: [Int] = [], genres: [String] = [],
                loadedAt: Date) {
        self.artist = artist
        self.related = related
        self.topTracks = topTracks
        self.genres = genres
        self.loadedAt = loadedAt
        version = Self.currentVersion
    }
}

/// The music that the user likes: the artists of the favorite songs and the favorite artists.
/// Deezer gives its own artist ids. Other services (Spotify) give only names.
public struct Taste: Codable, Hashable {
    public struct Artist: Codable, Hashable {
        public var name: String
        /// The number of favorite songs of the artist
        public var songs: Int
        /// The user marked the artist as a favorite
        public var isFavorite: Bool

        public init(name: String, songs: Int = 0, isFavorite: Bool = false) {
            self.name = name
            self.songs = songs
            self.isFavorite = isFavorite
        }

        /// How much the user likes the artist, to sort them
        var weight: Int { songs + (isFavorite ? 5 : 0) }

        /// The same artist in two services. Users often like the same songs in both, so
        /// the service with more songs counts.
        func combined(with other: Artist) -> Artist {
            Artist(name: name, songs: max(songs, other.songs), isFavorite: isFavorite || other.isFavorite)
        }

        /// More songs of the same artist in one service
        func adding(_ other: Artist) -> Artist {
            Artist(name: name, songs: songs + other.songs, isFavorite: isFavorite || other.isFavorite)
        }
    }

    /// By Deezer artist id
    public var artists: [Int: Artist]
    /// The artists of services without Deezer ids, by `Normalizer.key` of the name
    public var named: [String: Artist]?
    /// The services that the taste comes from (`ServiceID.rawValue`)
    public var services: Set<String>?
    public var loadedAt: Date

    public init(artists: [Int: Artist] = [:], named: [String: Artist] = [:], loadedAt: Date) {
        self.artists = artists
        self.named = named
        self.loadedAt = loadedAt
    }

    /// A taste from a service that gives names: each artist once, with all its songs.
    public init(names artists: [Artist], loadedAt: Date) {
        var named: [String: Artist] = [:]
        for artist in artists {
            let key = Normalizer.key(artist.name)
            guard !key.isEmpty else { continue }
            named[key] = named[key].map { $0.adding(artist) } ?? artist
        }
        self.init(named: named, loadedAt: loadedAt)
    }

    /// The tastes of two services together. The older date counts.
    public func merged(with other: Taste) -> Taste {
        var artists = self.artists
        for (id, artist) in other.artists { artists[id] = artists[id].map { $0.combined(with: artist) } ?? artist }
        var named = self.named ?? [:]
        for (key, artist) in other.named ?? [:] { named[key] = named[key].map { $0.combined(with: artist) } ?? artist }
        var result = Taste(artists: artists, named: named, loadedAt: min(loadedAt, other.loadedAt))
        result.services = (services ?? []).union(other.services ?? [])
        return result
    }

    /// All artists by `Normalizer.key` of the name. An artist in Deezer and in another
    /// service counts with the songs of the service with more.
    public var byKey: [String: Artist] {
        var result: [String: Artist] = [:]
        for artist in artists.values {
            let key = Normalizer.key(artist.name)
            if let old = result[key], old.weight >= artist.weight { continue }
            result[key] = artist
        }
        for (key, artist) in named ?? [:] {
            result[key] = result[key].map { $0.combined(with: artist) } ?? artist
        }
        return result
    }

    /// The artist with this Deezer id or this name, with the songs of all services
    func artist(id: Int?, name: String, byKey: [String: Artist]) -> Artist? {
        if let id, let artist = artists[id] { return byKey[Normalizer.key(artist.name)] ?? artist }
        return byKey[Normalizer.key(name)]
    }
}

/// Why a concert can be interesting for the user
public enum ConcertMatch: Hashable {
    /// The user likes an artist of the concert
    case favorite(artist: String, songs: Int, isFavorite: Bool)
    /// Deezer finds an artist of the concert related to artists that the user likes,
    /// the best liked first. `score`: how strong the relation is, see `ConcertMatcher`.
    case similar(to: [String], score: Double)

    public var isFavorite: Bool {
        if case .favorite = self { return true }
        return false
    }

    /// How likely the user likes the concert, to sort. Artists that the user likes come
    /// before all similar artists.
    public var score: Double {
        switch self {
        case .favorite(_, let songs, let isFavorite):
            return 100 + Double(min(songs, 20)) * 5 + (isFavorite ? 25 : 0)
        case .similar(_, let score):
            return min(score, 99)
        }
    }
}

extension Concert {
    /// The names to look up in a service, in groups. The resolver tries the first name of
    /// a group; only when the service does not know it, the other names of the group.
    /// "A & B (mit C, D u. a.)" gives [["A & B", "A", "B"], ["C"], ["D"]].
    public var artistNameGroups: [[String]] {
        var groups: [[String]] = []
        var main = name
        var bracketParts: [String] = []
        for match in name.matches(of: #/\(([^)]*)\)/#) {
            main = main.replacingOccurrences(of: String(match.0), with: " ")
            for item in String(match.1).split(separator: ",") {
                let item = Concert.withoutFillWords(String(item)).trimmingCharacters(in: .whitespaces)
                if !item.isEmpty { bracketParts.append(item) }
            }
        }
        main = Normalizer.clean(main)
        for segment in [main] + bracketParts {
            let parts = Normalizer.splitArtists(segment)
            var group = [segment]
            if parts.count > 1 { group += parts }
            group = group.filter { Normalizer.key($0).count >= 3 }
            if !group.isEmpty { groups.append(group) }
        }
        return groups
    }
}

extension Concert {
    /// The name without the artists in brackets: "Some Fest 2027 (mit A, B u. a.)" -> "Some Fest 2027"
    public var title: String {
        let title = Normalizer.clean(name.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression))
        return title.isEmpty ? name : title
    }

    /// The artists in brackets, or nil: "Some Fest 2027 (mit A, B u. a.)" -> "A, B u. a."
    public var lineup: String? {
        guard let match = name.firstMatch(of: #/\(([^)]*)\)/#) else { return nil }
        let text = String(match.1).replacingOccurrences(of: #"^\s*(mit|with|feat\.?)\s+"#, with: "",
                                                        options: [.regularExpression, .caseInsensitive])
        return text.isEmpty ? nil : text
    }
}

public enum ConcertMatcher {
    /// Words in the name of an event that is no concert
    /// Only words that no band name has: "Film School" and "The Divine Comedy" play music.
    static let otherEventWords = Pattern(#"\b(lesung|lesereise|vortrag|kurzfilm\w*|filmfestival|hörspiel|hoerspiel|kabarett|podiumsdiskussion|live-podcast)\b"#)

    /// Deezer genres that are no music. The names come in the language of the user's region.
    static let otherGenres: Set<String> = [
        "comedy", "hörbücher", "hoerbuecher", "audiobooks", "livres audio", "filme/videospiele", "films/games",
        "film/games", "kids", "kinder", "podcasts", "spoken word", "hörspiele",
    ]

    /// False for an event that is no concert: a reading, a film, comedy, or an event where
    /// Deezer knows none of the names. True while Deezer was not asked yet.
    public static func isMusic(_ concert: Concert, infos: [String: ArtistInfo]) -> Bool {
        if otherEventWords.matches(concert.name) { return false }
        let artists = artists(of: concert, infos: infos)
        // Not all names asked yet
        if artists.contains(where: { $0.info == nil }) { return true }
        let found = artists.compactMap { $0.info?.artist != nil ? $0.info : nil }
        guard !found.isEmpty else { return false }
        let musical = found.filter { info in
            let genres = (info.genres ?? []).map { $0.lowercased() }
            return genres.isEmpty || !genres.allSatisfy(otherGenres.contains)
        }
        return !musical.isEmpty
    }

    /// The genres of the first artist of the concert that has some
    public static func genres(of concert: Concert, infos: [String: ArtistInfo]) -> [String] {
        artists(of: concert, infos: infos).lazy.compactMap { $0.info?.genres }.first { !$0.isEmpty } ?? []
    }

    /// The most played tracks of the artists of the concert, `perArtist` of each artist
    public static func topTracks(of concert: Concert, infos: [String: ArtistInfo], perArtist: Int) -> [Int] {
        artists(of: concert, infos: infos).flatMap { ($0.info?.topTracks ?? []).prefix(perArtist) }
    }

    /// The picture of the first artist of the concert that has one
    public static func picture(of concert: Concert, infos: [String: ArtistInfo]) -> URL? {
        artists(of: concert, infos: infos).lazy.compactMap { $0.info?.artist?.picture }.first
    }

    /// A weaker relation is no match: with many favorite songs, nearly every artist has
    /// some related artist that the user likes.
    public static let minSimilarScore = 6.0

    /// The artists of a concert in Deezer: per group the first name that Deezer knows
    public static func artists(of concert: Concert, infos: [String: ArtistInfo]) -> [(name: String, info: ArtistInfo?)] {
        concert.artistNameGroups.flatMap { group -> [(name: String, info: ArtistInfo?)] in
            let key = Normalizer.key(group[0])
            if let info = infos[key], info.artist != nil { return [(group[0], info)] }
            // Only the parts of the group: the whole name is unknown.
            let parts = group.dropFirst().map { (name: $0, info: infos[Normalizer.key($0)]) }
            return parts.isEmpty ? [(group[0], infos[key])] : parts
        }
    }

    /// Why the concert can be interesting, or nil. `infos` by `Normalizer.key` of the name.
    public static func match(_ concert: Concert, infos: [String: ArtistInfo], taste: Taste,
                             tasteByKey: [String: Taste.Artist]? = nil) -> ConcertMatch? {
        let byKey = tasteByKey ?? taste.byKey
        let artists = artists(of: concert, infos: infos)

        // An artist of the concert that the user likes: by id, else by name.
        var best: Taste.Artist?
        for (name, info) in artists {
            let liked = taste.artist(id: info?.artist?.id, name: info?.artist?.name ?? name, byKey: byKey)
                ?? byKey[Normalizer.key(name)]
            if let liked, liked.weight > (best?.weight ?? -1) { best = liked }
        }
        if let best { return .favorite(artist: best.name, songs: best.songs, isFavorite: best.isFavorite) }

        // Related artists that the user likes. Each counts with how much the user likes it
        // (at most 10) and with its place in the list of Deezer: the first are the closest.
        var liked: [String: (artist: Taste.Artist, score: Double)] = [:]
        for (_, info) in artists {
            for (rank, related) in (info?.related ?? []).enumerated() {
                guard let artist = taste.artist(id: related.id, name: related.name, byKey: byKey) else { continue }
                let closeness = rank < 10 ? 1.0 : rank < 25 ? 0.6 : 0.3
                let score = Double(min(artist.weight, 10)) * closeness
                let key = Normalizer.key(artist.name)
                if score > liked[key]?.score ?? -1 { liked[key] = (artist, score) }
            }
        }
        let sorted = liked.values.sorted { $0.score != $1.score ? $0.score > $1.score : $0.artist.name < $1.artist.name }
        let score = sorted.reduce(0) { $0 + $1.score }
        guard score >= minSimilarScore else { return nil }
        return .similar(to: sorted.map(\.artist.name), score: score)
    }
}

/// The public Deezer API for artists. It needs no key and no cookies.
public enum DeezerArtistAPI {
    public static func searchURL(_ name: String) -> URL {
        var components = URLComponents(string: "https://api.deezer.com/search/artist")!
        components.queryItems = [URLQueryItem(name: "q", value: name), URLQueryItem(name: "limit", value: "10")]
        return components.url!
    }

    public static func relatedURL(_ id: Int) -> URL {
        URL(string: "https://api.deezer.com/artist/\(id)/related?limit=50")!
    }

    public static func topURL(_ id: Int) -> URL {
        URL(string: "https://api.deezer.com/artist/\(id)/top?limit=10")!
    }

    public static func albumURL(_ id: Int) -> URL {
        URL(string: "https://api.deezer.com/album/\(id)")!
    }

    private struct Top: Decodable {
        struct Track: Decodable {
            struct Album: Decodable { var id: Int }
            var id: Int
            var album: Album?
        }
        var data: [Track]?
        var error: APIError?
    }

    /// The track ids, and the album with the most of them
    public static func parseTop(_ data: Data) throws -> (tracks: [Int], album: Int?) {
        let top = try JSONDecoder().decode(Top.self, from: data)
        if top.error?.code == 4 { throw QuotaError() }
        let tracks = top.data ?? []
        var counts: [Int: Int] = [:]
        for track in tracks { if let album = track.album?.id { counts[album, default: 0] += 1 } }
        // The most tracks; with the same number, the album of the most played track
        let order = tracks.compactMap { $0.album?.id }
        let album = counts.max { a, b in
            a.value != b.value ? a.value < b.value : (order.firstIndex(of: a.key) ?? 0) > (order.firstIndex(of: b.key) ?? 0)
        }?.key
        return (tracks.map(\.id), album)
    }

    private struct Album: Decodable {
        struct Genres: Decodable {
            struct Genre: Decodable { var name: String }
            var data: [Genre]?
        }
        var genres: Genres?
        var error: APIError?
    }

    public static func parseGenres(_ data: Data) throws -> [String] {
        let album = try JSONDecoder().decode(Album.self, from: data)
        if album.error?.code == 4 { throw QuotaError() }
        return (album.genres?.data ?? []).map(\.name)
    }

    private struct List: Decodable {
        struct Item: Decodable {
            var id: Int
            var name: String
            var nb_fan: Int?
            var picture_medium: String?
        }
        var data: [Item]?
        var error: APIError?
    }

    private struct APIError: Decodable {
        var code: Int?
        var message: String?
    }

    public struct QuotaError: Error { public init() {} }

    private static func list(_ data: Data) throws -> [List.Item] {
        let list = try JSONDecoder().decode(List.self, from: data)
        // Code 4: too many requests. The caller tries again later.
        if list.error?.code == 4 { throw QuotaError() }
        return list.data ?? []
    }

    /// The artist with exactly this name (as `Normalizer.key`). With more than one, the one
    /// with the most fans.
    public static func parseSearch(_ data: Data, name: String) throws -> DeezerArtist? {
        let key = Normalizer.key(name)
        return try list(data)
            .filter { Normalizer.key($0.name) == key }
            .max { ($0.nb_fan ?? 0) < ($1.nb_fan ?? 0) }
            .map { DeezerArtist(id: $0.id, name: $0.name, picture: picture($0.picture_medium)) }
    }

    /// Without a picture, Deezer gives a link with an empty image id: ".../images/artist//250x250-..."
    static func picture(_ text: String?) -> URL? {
        guard let text, !text.contains("/artist//"), let url = URL(string: text), url.scheme == "https" else { return nil }
        return url
    }

    public static func parseRelated(_ data: Data) throws -> [DeezerArtist] {
        try list(data).map { DeezerArtist(id: $0.id, name: $0.name) }
    }
}
