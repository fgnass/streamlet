import Foundation

/// Sends a request to YouTube Music's own API (InnerTube) from the open page, so the
/// page adds its context and cookies.
public protocol InnerTubeClient {
    /// `endpoint` is for example "search" or "browse", `body` a JSON object without context.
    func post(_ endpoint: String, body: String) async throws -> Data
}

/// Searches YouTube Music with the requests of its web player.
public struct YouTubeMusicAdapter: SearchAdapter {
    public let service = ServiceID.youtubeMusic
    let client: InnerTubeClient

    public init(client: InnerTubeClient) {
        self.client = client
    }

    /// The search filters "Songs" and "Albums" of the web player.
    static let songsFilter = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
    static let albumsFilter = "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D"

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    public func searchTracks(_ query: String) async throws -> [SearchHit] {
        let data = try await client.post("search", body: Self.json(["query": query, "params": Self.songsFilter]))
        return Self.tracks(from: data)
    }

    public func searchAlbums(_ query: String) async throws -> [AlbumHit] {
        let data = try await client.post("search", body: Self.json(["query": query, "params": Self.albumsFilter]))
        return Self.albums(from: data)
    }

    public func albumTracks(_ album: AlbumHit) async throws -> [SearchHit] {
        let data = try await client.post("browse", body: Self.json(["browseId": album.id]))
        return Self.tracks(from: data, defaultArtists: album.artists)
    }

    // MARK: Answers

    /// A row of a result list. The answers are deep and change often, so the rows are
    /// found anywhere in the tree and read without a fixed structure.
    private struct Row {
        var columns: [[[String: Any]]]
        var videoID: String?
        var browseID: String?
        var artwork: URL?

        func text(_ column: Int) -> String {
            guard column < columns.count else { return "" }
            return columns[column].compactMap { $0["text"] as? String }.joined()
        }

        /// The artists of the second column. Artist names link to artist pages. Without
        /// links, the first part before " • " counts, after a type word like "Album".
        var artists: [String] {
            guard columns.count > 1 else { return [] }
            let runs = columns[1]
            let linked = runs.filter { run in
                let endpoint = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                let config = endpoint?["browseEndpointContextSupportedConfigs"] as? [String: Any]
                let music = config?["browseEndpointContextMusicConfig"] as? [String: Any]
                return (music?["pageType"] as? String) == "MUSIC_PAGE_TYPE_ARTIST"
            }.compactMap { $0["text"] as? String }
            if !linked.isEmpty { return linked }
            let parts = text(1).components(separatedBy: " • ")
            let types: Set<String> = ["Song", "Video", "Album", "Single", "EP"]
            guard let part = parts.first(where: { !types.contains($0) && !$0.isEmpty }) else { return [] }
            return Normalizer.splitArtists(part)
        }
    }

    private static func rows(in data: Data) -> [Row] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rows: [Row] = []
        var stack: [Any] = [root]
        var steps = 0
        while let node = stack.popLast(), steps < 500_000 {
            steps += 1
            if let object = node as? [String: Any] {
                if let renderer = object["musicResponsiveListItemRenderer"] as? [String: Any] {
                    rows.append(row(renderer))
                    continue
                }
                stack.append(contentsOf: object.values)
            } else if let array = node as? [Any] {
                stack.append(contentsOf: array.reversed())
            }
        }
        // Arrays go on the stack in reverse, so the rows keep the order of the page.
        return rows
    }

    private static func row(_ renderer: [String: Any]) -> Row {
        let columns = (renderer["flexColumns"] as? [[String: Any]] ?? []).map { column -> [[String: Any]] in
            let text = (column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any]
            return text?["runs"] as? [[String: Any]] ?? []
        }
        let videoID = (renderer["playlistItemData"] as? [String: Any])?["videoId"] as? String
        let browseID = ((renderer["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
        let thumbnails = (((renderer["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"]
            as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
        let artwork = Artwork.best(thumbnails.compactMap { t in (t["url"] as? String).map { ($0, t["width"] as? Int) } })
        return Row(columns: columns, videoID: videoID, browseID: browseID, artwork: artwork)
    }

    static func tracks(from data: Data, defaultArtists: [String] = []) -> [SearchHit] {
        rows(in: data).compactMap { row in
            guard let id = row.videoID, isID(id), let url = URL(string: "https://music.youtube.com/watch?v=\(id)") else { return nil }
            let artists = row.artists
            let plays = row.columns.indices.dropFirst().lazy.compactMap { playCount(row.text($0)) }.first
            return SearchHit(artists: artists.isEmpty ? defaultArtists : artists, title: row.text(0), url: url, plays: plays,
                             artwork: row.artwork)
        }
    }

    private static let plays = Pattern(#"^([\d.,]+)\s*([KMB])? plays?$"#)

    /// "5.7K plays" -> 5700, "1,234 plays" -> 1234. Streamlet asks in English.
    static func playCount(_ text: String) -> Int? {
        guard let m = plays.firstMatch(in: text.trimmingCharacters(in: .whitespaces)), let number = m[1] else { return nil }
        let factor: Double
        switch m[2]?.uppercased() {
        case "K": factor = 1_000
        case "M": factor = 1_000_000
        case "B": factor = 1_000_000_000
        default: factor = 1
        }
        // A suffix has decimals ("5.7K"); without one, "," and "." group thousands.
        let digits = factor == 1 ? number.filter(\.isNumber) : number.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(digits), value.isFinite, value < 1e7 else { return nil }
        return Int(value * factor)
    }

    static func albums(from data: Data) -> [AlbumHit] {
        rows(in: data).compactMap { row in
            guard let id = row.browseID, id.hasPrefix("MPREb_"), id.count <= 40,
                  id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
                  let url = URL(string: "https://music.youtube.com/browse/\(id)") else { return nil }
            return AlbumHit(artists: row.artists, title: row.text(0), url: url, id: id, artwork: row.artwork)
        }
    }

    /// YouTube video ids are 11 letters, digits, "-" and "_".
    static func isID(_ text: String) -> Bool {
        text.count == 11 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// The video id of a track link: "https://music.youtube.com/watch?v=ID" gives "ID".
    public static func videoID(_ url: URL) -> String? {
        guard let host = url.host, ServiceID.forHost(host) == .youtubeMusic,
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
              isID(id) else { return nil }
        return id
    }
}
