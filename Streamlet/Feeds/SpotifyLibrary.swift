import Foundation

/// Reads the library of the user from the answers of Spotify's web player: the liked
/// songs and the followed artists.
///
/// The answers change with new versions of the player. So the reader does not follow a
/// fixed path: it looks for tracks and artists by their URIs ("spotify:track:…",
/// "spotify:artist:…") anywhere in the answer.
public enum SpotifyLibrary {
    /// The liked songs, `limit` from `offset` on
    public static let likedSongs = SpotifyAdapter.Operation(
        name: "fetchLibraryTracks", hash: "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240")
    /// The library of the left column; with a filter only the followed artists
    public static let library = SpotifyAdapter.Operation(
        name: "libraryV3", hash: "83c39c86ce0bd2f045ba068154ef1bf7a75483951fa1c7f1bf28a77b9540f38c")

    /// Spotify gives at most this many songs in one answer.
    public static let pageSize = 500
    /// Not more pages than this: 20000 songs
    public static let maxPages = 40

    public static func likedSongsVariables(offset: Int) -> String {
        json(["offset": offset, "limit": pageSize])
    }

    public static func followedArtistsVariables(offset: Int) -> String {
        json(["filters": ["Artists"], "order": NSNull(), "textFilter": "", "features": ["LIKED_SONGS"],
              "limit": pageSize, "offset": offset, "flatten": false, "expandedFolders": [],
              "folderUri": NSNull(), "includeFoldersWhenFlattening": true])
    }

    public struct Song: Equatable {
        public var uri: String
        /// The names of the artists of the song, not of its album
        public var artists: [String]
    }

    public struct Page<Item> {
        public var items: [Item]
        /// The number of all items in the library, when the answer tells it
        public var total: Int?
    }

    public struct AnswerError: LocalizedError {
        public var message: String
        public var errorDescription: String? { "Spotify did not give the library: \(message)" }
    }

    /// The songs of one answer of `likedSongs`. Each song once, in the order of the answer.
    public static func songs(from data: Data) throws -> Page<Song> {
        let root = try answer(data)
        var songs: [Song] = []
        var seen = Set<String>()
        visit(root) { object in
            guard let uri = uri(of: object, kind: "track"), !seen.contains(uri) else { return true }
            seen.insert(uri)
            songs.append(Song(uri: uri, artists: artistNames(in: object)))
            // The parts of a song are no further songs.
            return false
        }
        return Page(items: songs, total: total(in: root))
    }

    /// The names of the artists of one answer of `library` with the artist filter
    public static func artists(from data: Data) throws -> Page<String> {
        let root = try answer(data)
        var names: [String] = []
        var seen = Set<String>()
        visit(root) { object in
            guard let uri = uri(of: object, kind: "artist") else { return true }
            if !seen.contains(uri), let name = name(of: object) {
                seen.insert(uri)
                names.append(name)
            }
            return false
        }
        return Page(items: names, total: total(in: root))
    }

    /// The artists of the songs, with the number of songs of each
    public static func taste(songs: [Song], followed: [String], loadedAt: Date) -> Taste {
        var artists: [Taste.Artist] = []
        for song in songs {
            // A song with the same artist twice counts once.
            var seen = Set<String>()
            for name in song.artists where seen.insert(Normalizer.key(name)).inserted {
                artists.append(Taste.Artist(name: name, songs: 1))
            }
        }
        artists += followed.map { Taste.Artist(name: $0, isFavorite: true) }
        return Taste(names: artists, loadedAt: loadedAt)
    }

    /// Reads the liked songs and the followed artists, page by page. Without the liked
    /// songs there is no taste. The followed artists only add to it.
    public static func read(client: GraphQLClient, now: Date = Date()) async throws -> Taste {
        let liked = try await all { try Self.songs(from: await client.query(likedSongs, variables: likedSongsVariables(offset: $0))) }
        let followed = (try? await all {
            try Self.artists(from: await client.query(library, variables: followedArtistsVariables(offset: $0)))
        }) ?? []
        return taste(songs: liked, followed: followed, loadedAt: now)
    }

    /// All items of a list in pages. It stops at the number that Spotify tells, else at a
    /// page that is not full.
    static func all<Item>(_ page: (Int) async throws -> Page<Item>) async throws -> [Item] {
        var items: [Item] = []
        for _ in 0..<maxPages {
            let next = try await page(items.count)
            items += next.items
            if next.items.isEmpty { break }
            if let total = next.total { if items.count >= total { break } } else if next.items.count < pageSize { break }
        }
        return items
    }

    // MARK: Reading the answer

    private static func answer(_ data: Data) throws -> Any {
        let root = try JSONSerialization.jsonObject(with: data)
        if let object = root as? [String: Any], object["data"] == nil || object["data"] is NSNull {
            let errors = object["errors"] as? [[String: Any]] ?? []
            throw AnswerError(message: errors.compactMap { $0["message"] as? String }.first ?? "no data")
        }
        return root
    }

    /// Visits the objects in the tree, parents first. `body` returns false to skip the
    /// children of an object.
    private static func visit(_ value: Any, _ body: ([String: Any]) -> Bool) {
        if let object = value as? [String: Any] {
            guard body(object) else { return }
            // In a stable order, so songs keep the order of the answer.
            for key in object.keys.sorted() { visit(object[key]!, body) }
        } else if let array = value as? [Any] {
            for item in array { visit(item, body) }
        }
    }

    /// The URI of the object when it is a thing of this kind: "spotify:<kind>:<id>"
    private static func uri(of object: [String: Any], kind: String) -> String? {
        for key in ["_uri", "uri"] {
            if let uri = object[key] as? String, SpotifyAdapter.id(uri, kind: kind) != nil { return uri }
        }
        return nil
    }

    private static func name(of object: [String: Any]) -> String? {
        if let name = (object["profile"] as? [String: Any])?["name"] as? String, !name.isEmpty { return name }
        if let name = object["name"] as? String, !name.isEmpty { return name }
        if let data = object["data"] as? [String: Any] { return name(of: data) }
        return nil
    }

    /// The artists in a song. The artists of its album do not count: on a sampler the
    /// album artist is "Various Artists".
    private static func artistNames(in song: [String: Any]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        func collect(_ value: Any) {
            if let object = value as? [String: Any] {
                if uri(of: object, kind: "artist") != nil {
                    if let name = name(of: object), seen.insert(name).inserted { names.append(name) }
                    return
                }
                for key in object.keys.sorted() where !key.lowercased().hasPrefix("album") {
                    collect(object[key]!)
                }
            } else if let array = value as? [Any] {
                array.forEach(collect)
            }
        }
        collect(song)
        return names
    }

    /// The first "totalCount" next to a list of items
    private static func total(in root: Any) -> Int? {
        var result: Int?
        visit(root) { object in
            guard result == nil else { return false }
            if object["items"] is [Any], let total = object["totalCount"] as? Int { result = total }
            return result == nil
        }
        return result
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
