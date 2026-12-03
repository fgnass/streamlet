import Foundation

/// Asks a service which tracks one of its players or links stands for. All requests are
/// public and need no key: YouTube's oEmbed, Spotify's embed pages, Bandcamp's player and
/// pages, Deezer's API.
public struct EmbedReader {
    public typealias Fetch = (URL) async throws -> Data
    let fetch: Fetch

    public init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// The candidates of an embed, or none when the service does not know it.
    public func candidates(for embed: Embed) async -> [Candidate] {
        guard let url = Self.requestURL(for: embed), let data = try? await fetch(url) else { return [] }
        return Self.candidates(for: embed, from: data)
    }

    static func requestURL(for embed: Embed) -> URL? {
        switch embed {
        case .youtube(let id):
            return URL(string: "https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D\(id)")
        case .spotify(let kind, let id):
            return URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")
        case .deezer(let kind, let id):
            return URL(string: "https://api.deezer.com/\(kind)/\(id)")
        case .bandcampPlayer(let url), .bandcampPage(let url):
            return url
        }
    }

    static func candidates(for embed: Embed, from data: Data) -> [Candidate] {
        switch embed {
        case .youtube(let id): return youTube(data, videoID: id)
        case .spotify(let kind, _): return spotify(data, kind: kind)
        case .deezer(let kind, _): return deezer(data, kind: kind)
        case .bandcampPlayer(let url): return bandcampPlayer(data, trackID: bandcampTrackID(url))
        case .bandcampPage: return bandcampPage(data)
        }
    }

    private static func json(_ data: Data) -> [String: Any]? {
        guard data.count <= 4_000_000 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func html(_ data: Data) -> String? {
        guard data.count <= 4_000_000 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: YouTube

    /// The oEmbed answer has the title of the video and the name of the channel.
    static func youTube(_ data: Data, videoID: String) -> [Candidate] {
        guard let answer = json(data), let title = answer["title"] as? String,
              let track = VideoTitle.track(title: title, channel: answer["author_name"] as? String ?? "") else { return [] }
        // The same video plays in YouTube Music.
        let links = URL(string: "https://music.youtube.com/watch?v=\(videoID)").map { [ServiceLink(service: .youtubeMusic, url: $0)] } ?? []
        return [Candidate(item: .track([track]), knownLinks: links)]
    }

    // MARK: Spotify

    /// The embed page has its entity as JSON in `__NEXT_DATA__`: a track with artists,
    /// an album with its artists as subtitle, a playlist with its track list.
    static func spotify(_ data: Data, kind: String) -> [Candidate] {
        guard let page = html(data),
              let script = GenericReader.elements(in: page, open: "<script id=\"__NEXT_DATA__\"", close: "</script>", limit: 1).first,
              let root = try? JSONSerialization.jsonObject(with: Data(script.utf8)),
              let entity = find("entity", in: root) as? [String: Any] else { return [] }
        let title = entity["name"] as? String ?? entity["title"] as? String ?? ""
        switch kind {
        case "track":
            let artists = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            let track = SpotifyTrack(title: title, artists: artists, uri: entity["uri"] as? String ?? "")
            return PageInterpreter.spotifyTrack(track).map { [$0] } ?? []
        case "album":
            let artists = Normalizer.splitArtists(entity["subtitle"] as? String ?? "")
            guard !title.isEmpty, !artists.isEmpty else { return [] }
            return [Candidate(item: .album(AlbumRef(artists: artists, title: title)))]
        default:
            return (entity["trackList"] as? [[String: Any]] ?? []).compactMap { t in
                PageInterpreter.spotifyTrack(SpotifyTrack(title: t["title"] as? String ?? "",
                                                          artists: t["subtitle"] as? String ?? "",
                                                          uri: t["uri"] as? String ?? ""))
            }
        }
    }

    /// The first value with the key, depth first.
    private static func find(_ key: String, in root: Any) -> Any? {
        var stack: [(Any, Int)] = [(root, 0)]
        var steps = 0
        while let (node, depth) = stack.popLast(), steps < 100_000 {
            steps += 1
            guard depth < 40 else { continue }
            if let object = node as? [String: Any] {
                if let value = object[key] { return value }
                stack.append(contentsOf: object.values.map { ($0, depth + 1) })
            } else if let array = node as? [Any] {
                stack.append(contentsOf: array.map { ($0, depth + 1) })
            }
        }
        return nil
    }

    // MARK: Deezer

    static func deezer(_ data: Data, kind: String) -> [Candidate] {
        guard let answer = json(data), answer["error"] == nil else { return [] }
        func track(_ t: [String: Any]) -> Candidate? {
            guard let title = t["title"] as? String, let artist = (t["artist"] as? [String: Any])?["name"] as? String,
                  let id = t["id"] as? NSNumber else { return nil }
            var ref = TracklistParser.track(artist: artist, title: title)
            if ref.version == nil, let version = t["title_version"] as? String {
                let cleaned = version.trimmingCharacters(in: CharacterSet(charactersIn: " ()[]"))
                if !cleaned.isEmpty { ref.version = cleaned }
            }
            let links = URL(string: "https://www.deezer.com/track/\(id.int64Value)").map { [ServiceLink(service: .deezer, url: $0)] } ?? []
            return Candidate(item: .track([ref]), knownLinks: links)
        }
        switch kind {
        case "track":
            return track(answer).map { [$0] } ?? []
        case "album":
            guard let title = answer["title"] as? String,
                  let artist = (answer["artist"] as? [String: Any])?["name"] as? String else { return [] }
            return [Candidate(item: .album(AlbumRef(artists: Normalizer.splitArtists(artist), title: title)))]
        default:
            let tracks = ((answer["tracks"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            return tracks.compactMap(track)
        }
    }

    // MARK: Bandcamp

    /// "…/EmbeddedPlayer/v=2/track=776917821/album=1638316783/…" -> "776917821"
    static func bandcampTrackID(_ url: URL) -> String? {
        let segments = url.pathComponents + (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .map { "\($0.name)=\($0.value ?? "")" } ?? [])
        return segments.first { $0.hasPrefix("track=") }.map { String($0.dropFirst(6)) }
    }

    /// The player has its album and tracks in the attribute `data-player-data`. A player
    /// for one track names it; an album player stands for the album.
    static func bandcampPlayer(_ data: Data, trackID: String?) -> [Candidate] {
        guard let page = html(data),
              let start = page.range(of: "data-player-data=\""),
              let end = page[start.upperBound...].firstIndex(of: "\""),
              let player = json(Data(GenericReader.decodeEntities(String(page[start.upperBound..<end])).utf8)) else { return [] }
        let albumArtist = player["artist"] as? String ?? ""
        let tracks = player["tracks"] as? [[String: Any]] ?? []
        func candidate(_ t: [String: Any]) -> Candidate? {
            guard let title = t["title"] as? String, !title.isEmpty else { return nil }
            let artist = (t["artist"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? albumArtist
            guard !artist.isEmpty else { return nil }
            return Candidate(item: .track([TracklistParser.track(artist: artist, title: title)]))
        }
        if let trackID, let track = tracks.first(where: { ($0["id"] as? NSNumber)?.stringValue == trackID }) {
            return candidate(track).map { [$0] } ?? []
        }
        if let album = player["album_title"] as? String, !album.isEmpty, !albumArtist.isEmpty {
            return [Candidate(item: .album(AlbumRef(artists: Normalizer.splitArtists(albumArtist), title: album)))]
        }
        return tracks.prefix(1).compactMap(candidate)
    }

    /// Bandcamp's track and album pages describe themselves in JSON-LD.
    static func bandcampPage(_ data: Data) -> [Candidate] {
        guard let page = html(data) else { return [] }
        let scripts = GenericReader.elements(in: page, open: "<script type=\"application/ld+json\"", close: "</script>", limit: 5)
        return GenericReader.structuredCandidates(scripts)
    }
}

/// Reads artist and title from the title of a music video.
public enum VideoTitle {
    /// Words in brackets that only describe the video: "(Official Music Video)", "[HD]"
    private static let videoWords: Set<String> = [
        "official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "hd", "hq", "4k",
        "music", "clip", "videoclip", "mv", "premiere", "new", "single", "out", "now", "full", "song"
    ]
    private static let trailingBracket = Pattern(#"^(.*?)\s*[(\[]([^()\[\]]*)[)\]]$"#)
    /// ‘Title’, “Title”, „Title“, "Title" or 'Title'. An apostrophe inside a word does not
    /// open or close a quote.
    private static let quoted = Pattern(#"^(.*?)\s*(?:‘(.+?)’|“(.+?)”|„(.+?)[“”]|"(.+?)"|«(.+?)»|(?:^|(?<=\s))'(.+?)')(?=$|[\s,.;:!?)\]])\s*(.*)$"#)

    public static func track(title raw: String, channel: String) -> TrackRef? {
        var title = Normalizer.clean(GenericReader.decodeEntities(raw))
        // "Song | Live at …" or "Artist - Song | Label"
        if let bar = title.range(of: " | ") { title = String(title[..<bar.lowerBound]) }
        while let m = trailingBracket.firstMatch(in: title), let head = m[1], let inner = m[2],
              !Normalizer.tokens(inner).isEmpty, Normalizer.tokens(inner).allSatisfy(videoWords.contains) {
            title = head
        }
        let artistName = channelArtist(channel)
        if let (left, right) = TracklistParser.parts(of: title).first {
            // Most videos put the artist first. The channel can tell otherwise.
            let channelKey = Normalizer.key(artistName)
            if !channelKey.isEmpty, Normalizer.key(right) == channelKey, Normalizer.key(left) != channelKey {
                return TracklistParser.track(artist: right, title: left)
            }
            return TracklistParser.track(artist: left, title: right)
        }
        if let m = quoted.firstMatch(in: title), let song = m[2] ?? m[3] ?? m[4] ?? m[5] ?? m[6] ?? m[7] {
            var artist = (m[1] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " :-–—"))
            if artist.isEmpty { artist = artistName }
            guard !artist.isEmpty else { return nil }
            return TracklistParser.track(artist: artist, title: song)
        }
        guard !artistName.isEmpty, !title.isEmpty else { return nil }
        return TracklistParser.track(artist: artistName, title: title)
    }

    /// "Adele - Topic" and "AdeleVEVO" -> "Adele"
    static func channelArtist(_ channel: String) -> String {
        var name = Normalizer.clean(channel)
        for suffix in [" - Topic", "VEVO", " Official", " Music"] where name.hasSuffix(suffix) && name.count > suffix.count {
            name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return name
    }
}
